# AskMeCompanion architecture and API map

This document describes the architecture implemented in this repository as of November 19, 2026. The resident and caregiver experiences are two modes of the same SwiftUI application and share one Supabase development backend.

## System sketch

```mermaid
flowchart LR
    subgraph iOS[AskMeCompanion iOS app]
        RV[Resident UI<br/>Maggie's iPhone]
        CV[Caregiver UI<br/>Erica's iPhone or simulator]
        AM[AppModel<br/>UI state and orchestration]
        SC[SupabaseCompanionService<br/>HTTP and DTO mapping]
        SP[SpeechController<br/>Apple Speech and AVSpeechSynthesizer]
        KC[Keychain<br/>access and refresh token]
        CACHE[Resident snapshot cache<br/>Application Support JSON]

        RV --> AM
        CV --> AM
        RV --> SP
        AM --> SC
        SC <--> KC
        SC <--> CACHE
    end

    subgraph Supabase[Supabase project]
        AUTH[Supabase Auth]
        EDGE[Edge Functions<br/>resident-safe operations]
        REST[PostgREST<br/>caregiver CRUD and RPC]
        DB[(Postgres + RLS)]
        STORE[(Private event-photos bucket)]

        AUTH --> DB
        EDGE --> DB
        REST --> DB
        EDGE --> STORE
    end

    subgraph Optional[Optional integrations]
        WEBHOOK[Help notification webhook]
        VOICE[Voice session broker<br/>OpenAI Live or Amazon Nova Sonic]
    end

    SC -->|/auth/v1| AUTH
    SC -->|/functions/v1| EDGE
    SC -->|/rest/v1| REST
    EDGE -. optional out-of-app alert .-> WEBHOOK
    SC -. optional short-lived voice session .-> VOICE
```

## Application layers

| Layer | Main files | Responsibility |
|---|---|---|
| App composition | `MyApp.swift`, `AppConfiguration.swift` | Selects local or Supabase service, resident or caregiver mode, and voice provider. |
| Views | `ResidentViews.swift`, `CaregiverViews.swift`, `ContentView.swift` | Resident question/timeline/support UI and caregiver timeline/facts/requests/decisions/access UI. |
| State and workflows | `AppModel.swift` | Authentication state, selected resident, loading, question flow, help handoff, caregiver actions, and foreground refresh. |
| Domain contracts | `CompanionModels.swift`, `CompanionService.swift` | App-facing models and service protocols. `LocalCompanionService` is the offline/demo implementation. |
| Remote adapter | `SupabaseCompanionService.swift` | Authentication, Edge Function calls, PostgREST queries, RPC calls, response decoding, session refresh, and snapshot caching. |
| Speech | `SpeechController.swift` | Apple speech recognition, microphone endpoint detection, and spoken responses. |
| Image questions | `CameraCaptureView.swift`, `ImageQuestionAnalyzer.swift` | Explicit camera capture and non-retained, on-device Vision classification with confidence and sensitive-category fallbacks. |
| Optional hosted voice | `VoiceSessionBroker.swift` | Requests a short-lived provider session without embedding provider secrets in the app. |
| Backend | `supabase/functions`, `supabase/migrations` | Resident-safe functions, help routing, database schema, RLS policies, RPCs, fixtures, and storage authorization. |

## Runtime modes

### Resident mode

The resident device uses a `resident_device` access grant plus an active `registered_devices` row. It does not read raw events directly.

1. The app restores a Supabase session from Keychain.
2. `get-resident-snapshot` returns Maggie's profile, local date, prompts, and resident-visible events for the current local day.
3. A question is sent to `ask-resident-question`.
4. The function evaluates confirmed event data and records `answer_decisions` and `decision_checks`.
5. If the answer needs a person, tapping **Ask Erica** calls `create-help-request` with a new idempotency key.
6. The request is persisted and assigned to authorized caregivers. The caregiver inbox is the primary delivery channel; an external webhook is optional.
7. The resident can poll `get-help-request-status` for acknowledgement or response.
8. If an administrator has recorded image-question consent, the resident may explicitly open the camera. Vision classification runs on-device; no captured image is uploaded or retained, and uncertain or sensitive results use the caregiver fallback.

### Caregiver mode

The caregiver signs in through Supabase Auth and needs an active resident-scoped grant with the necessary capabilities.

1. The app reads the caregiver profile and available resident grants.
2. The selected grant defines which screens and mutations are allowed.
3. Caregiver data is read through PostgREST under row-level security.
4. Sensitive state transitions use database RPCs so validation, revision checks, audit writes, and state changes occur atomically.
5. Data reloads after authentication, resident selection, and app foregrounding.

## Authentication APIs

Base URL: `https://<project-ref>.supabase.co/auth/v1`

| Method and path | Used for | Request notes |
|---|---|---|
| `POST /token?grant_type=password` | Sign in a resident device or caregiver | Email and password. Saves access/refresh tokens to Keychain. |
| `POST /token?grant_type=refresh_token` | Refresh an expired session | Refresh token; retried automatically after an HTTP 401. |
| `POST /signup` | Create an account | Email, password, and `display_name` metadata. Account creation alone grants no resident access. |
| `POST /recover` | Start password recovery | Sends the configured recovery email/OTP. |
| `POST /verify` | Verify a recovery OTP | Returns a temporary authenticated session. |
| `PUT /user` | Set the recovered password | Requires the recovery access token. |

The iOS app uses the Supabase publishable key. Service-role credentials are restricted to trusted Edge Function infrastructure.

## Edge Function APIs

Base URL: `https://<project-ref>.supabase.co/functions/v1`

Every endpoint requires a Bearer token. The resident question/help endpoints require an authorized resident-device session; photo upload requires an authorized caregiver session.

| Method and endpoint | Request | Response and side effects |
|---|---|---|
| `POST /get-resident-snapshot` | Empty JSON object | Returns resident identity, timezone, local date, location summary, prompts, and today's confirmed resident-visible events. Reads `residents` and `resident_visible_events`. |
| `POST /ask-resident-question` | `{ "question": String }` | Returns the resident-safe answer, outcome, confirmation information, and next action. Writes `answer_decisions` and `decision_checks`. |
| `POST /create-help-request` | `{ "idempotencyKey": UUID, "questionSummary": String, "priority": "normal" \| "urgent" }` | Creates or reuses a request, assigns authorized recipients, and returns lifecycle timestamps. A persisted caregiver-inbox request is marked `sent`; a configured webhook additionally sends an out-of-app notification. |
| `POST /get-help-request-status` | `{ "requestID": UUID }` | Returns current lifecycle, timestamps, and a resident-safe failure message. It retries requests that are still `created` or `failed`. |
| `POST /upload-event-photo` | `{ "eventID": UUID, "imageBase64": String, "mimeType": String }` | Verifies caregiver capability and active photo consent, uploads to the private `event-photos` bucket, creates `media_authorizations`, and writes an audit entry. |

### Help-request lifecycle

```text
created -> routing -> sent -> acknowledged -> responding -> transferred -> closed
                     \-> failed (provider or authorization failure)
```

When no notification webhook is configured, successful persistence and caregiver assignment move the request directly to `sent`. When a webhook is configured and rejects every recipient notification, the request becomes `failed`.

## Caregiver PostgREST APIs

Base URL: `https://<project-ref>.supabase.co/rest/v1`

All requests carry the publishable key and the caregiver Bearer token. Row-level security restricts every result to active resident grants and capabilities.

### Reads

| Method and resource | Purpose |
|---|---|
| `GET /user_profiles` | Loads the signed-in caregiver's display name. |
| `GET /resident_access` | Loads selectable residents, relationship, capability set, and grant lifecycle. Also powers access administration for administrators. |
| `GET /events` | Loads caregiver-visible facts/events. Current app query filters by resident and `valid_until > now()` using the Supabase clock. |
| `GET /answer_decisions` with embedded `decision_checks` | Loads staff-only question decision history and unresolved items. |
| `GET /help_requests` with embedded `help_recipients` | Loads resident help requests and their assigned recipients, newest update first. |
| `GET /audit_entries` | Loads the resident-scoped audit trail. |
| `GET /access_invitations` | Loads active and historical resident access invitations for administrators. |

### Direct event writes

| Method and resource | Purpose |
|---|---|
| `POST /events` | Creates a caregiver event draft. |
| `PATCH /events?id=eq.<event-id>&resident_id=eq.<resident-id>&state=eq.draft` | Updates an existing draft. |

### Database RPCs

| Method and endpoint | Purpose |
|---|---|
| `POST /rpc/confirm_event_draft` | Confirms the exact previewed draft revision and records confirmation/audit data atomically. |
| `POST /rpc/complete_event` | Marks a confirmed event complete with revision checking. |
| `POST /rpc/transition_event_lifecycle` | Cancels, expires, or revokes an event. |
| `POST /rpc/update_help_request` | Acknowledges, responds to, transfers, closes, or records delivery failure for a help request. |
| `POST /rpc/create_access_invitation` | Creates a resident-scoped, capability-limited invitation and returns the one-time token. |
| `POST /rpc/accept_access_invitation` | Accepts an invitation; resident-device invitations also register a hashed device identifier. |
| `POST /rpc/update_resident_access` | Suspends, resumes, or revokes an existing access grant. |
| `POST /rpc/revoke_access_invitation` | Revokes an unused invitation. |
| `POST /rpc/deactivate_my_account` | Revokes the caller's access and deactivates the profile. |

## Optional external APIs

| Integration | Interface | Current role |
|---|---|---|
| Apple Speech | `SFSpeechRecognizer` | Converts resident speech to text. Availability can depend on device, locale, and Apple's speech service. |
| Apple speech synthesis | `AVSpeechSynthesizer` | Reads resident-facing answers aloud. |
| Help notification provider | Authenticated HTTPS webhook configured with `HELP_NOTIFICATION_WEBHOOK_URL` and `HELP_NOTIFICATION_WEBHOOK_TOKEN` | Optional out-of-app caregiver alert. The JSON payload includes request, resident, recipient, question, and priority identifiers. |
| Voice session broker | Configured `VOICE_SESSION_BROKER_URL` | Optional endpoint returning a short-lived OpenAI Live or Amazon Nova Sonic session descriptor. Provider keys remain server-side. The current default is Apple on-device speech. |

## Core database model

```mermaid
erDiagram
    AUTH_USERS ||--|| USER_PROFILES : has
    AUTH_USERS ||--o{ RESIDENT_ACCESS : receives
    RESIDENTS ||--o{ RESIDENT_ACCESS : scopes
    RESIDENTS ||--o{ REGISTERED_DEVICES : authorizes
    RESIDENTS ||--o{ EVENTS : owns
    EVENTS ||--o{ EVENT_REVISIONS : versions
    EVENTS ||--o{ CONFIRMATIONS : confirms
    RESIDENTS ||--o{ ANSWER_DECISIONS : records
    ANSWER_DECISIONS ||--o{ DECISION_CHECKS : explains
    RESIDENTS ||--o{ HELP_REQUESTS : requests
    HELP_REQUESTS ||--o{ HELP_RECIPIENTS : assigns
    HELP_RECIPIENTS ||--o{ NOTIFICATION_ATTEMPTS : delivers
    RESIDENTS ||--o{ CONSENT_RECORDS : grants
    EVENTS ||--o{ MEDIA_AUTHORIZATIONS : authorizes
    RESIDENTS ||--o{ AUDIT_ENTRIES : audits
    RESIDENTS ||--o{ ACCESS_INVITATIONS : invites
```

Important tables and projections:

| Object | Role |
|---|---|
| `residents` | Resident identity, timezone, location summary, and active status. |
| `user_profiles` | Human-readable identity and account lifecycle for Auth users. |
| `resident_access` | Resident-scoped role, capabilities, acceptance, suspension, expiration, and revocation. |
| `registered_devices` | Additional authorization required for a resident device. |
| `events` | Raw caregiver-managed facts and scheduled events. |
| `resident_visible_events` | Restricted resident-safe projection of confirmed visible events. |
| `event_revisions`, `confirmations` | Immutable history and source confirmation records. |
| `answer_decisions`, `decision_checks` | Staff-visible record of how a resident answer was selected or declined. |
| `help_requests`, `help_recipients`, `notification_attempts` | Help handoff, caregiver assignment, and optional provider delivery attempts. |
| `consent_records`, `media_authorizations` | Consent and authorization for private event photos. |
| `audit_entries` | Resident-scoped operational audit log. |
| `access_invitations` | One-time hashed invitation tokens and invitation lifecycle. |

## Authorization model

Roles describe the relationship; capabilities permit operations.

| Role | Typical capabilities |
|---|---|
| `resident_device` | `view_timeline`; also requires an active registered device. |
| `caregiver` | `view_timeline`, `prepare_drafts`, `confirm_information`, `manage_help_requests`. |
| `family` | `view_timeline`. |
| `admin` | Caregiver capabilities plus `administer_access`. |

Security boundaries:

- Resident devices use Edge Functions for server-curated output and cannot select raw `events`.
- Caregiver reads and writes are protected by Postgres row-level security.
- RPCs repeat authorization and revision checks inside the database transaction.
- Account creation does not imply resident access; access comes from a grant or accepted invitation.
- Raw decision reasoning, matched record IDs, service credentials, and provider credentials are never returned to resident UI.
- Event photos are private and require both caregiver capability and current resident consent.

## Time and schedule handling

- Resident snapshots calculate the current day in the resident's stored timezone (`America/New_York` for Maggie).
- Caregiver event validity uses the Supabase server clock (`valid_until > now()`), avoiding incorrect filtering when a device clock differs.
- `20261119000400_refresh_three_week_schedule.sql` generates a rolling 21-day fictional schedule for Maggie.
- The caregiver list sorts events by `starts_at`; the resident snapshot returns only the current local day's confirmed, visible events.

## Configuration and deployment

The app reads these configuration values from process environment or `Info.plist`:

| Key | Purpose |
|---|---|
| `ASKME_SERVICE_ENVIRONMENT` | `local`, `development`, `staging`, or `production`. |
| `SUPABASE_URL` | Supabase project URL. |
| `SUPABASE_ANON_KEY` | Supabase publishable/anonymous key. |
| `ASKME_DEVICE_EMAIL`, `ASKME_DEVICE_PASSWORD` | Optional Debug-only bootstrap credentials supplied through a private per-user scheme; Release ignores them. |
| `ASKME_VOICE_PROVIDER` | `appleOnDevice`, `openAILive`, or `amazonNovaSonic`. |
| `VOICE_SESSION_BROKER_URL` | Required HTTPS broker URL for hosted voice providers. |
| `ASKME_NOTIFICATION_DELIVERY` | `inAppOnly` by default; set to `apns` only when push signing and provider credentials are configured. |

Supabase deployment units:

- Database changes: ordered files in `supabase/migrations`, deployed with `supabase db push`.
- Edge Functions: directories under `supabase/functions`, deployed individually with `supabase functions deploy <name>`.
- Edge Function secrets: configured with `supabase secrets set`; secrets are not stored in the iOS app.

## Key end-to-end flows

### Answered resident question

```text
Resident UI -> AppModel -> ask-resident-question
            -> confirmed events + confirmations
            -> answer decision/check audit records
            -> resident-safe answer -> spoken/displayed response
```

### Unanswered question sent to Erica

```text
Resident asks question -> no confirmed answer -> resident taps Ask Erica
-> create-help-request (unique idempotency key)
-> help_requests + authorized help_recipients
-> lifecycle sent
-> caregiver app refreshes help_requests
-> Erica acknowledges/responds through update_help_request RPC
-> resident polls get-help-request-status
```

### Caregiver confirms information

```text
Caregiver creates/edits draft -> previews exact revision
-> confirm_event_draft RPC
-> event becomes confirmed + confirmation + revision/audit record
-> resident snapshot can expose it when visible, current, and valid
```
