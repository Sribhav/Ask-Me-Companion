# Ask Me Companion

Ask Me Companion is a SwiftUI prototype for a resident-facing care companion. It lets Maggie ask a question by speaking, displays only answers supported by confirmed care data, presents a verified timeline of her day, and hands unanswered questions to authorized people.

The project is deliberately split into two experiences:

- **Resident mode** is calming, voice-first, and contains no internal decision trace.
- **Caregiver mode** manages fictional facts, confirmations, help requests, and audit activity.

Only fictional data should be used until remote authentication, authorization policies, consent, retention, and notification delivery are implemented and verified.

## Current status

The app currently provides:

- A native SwiftUI port of the resident states in `resident-screen.html`.
- Automatic foreground speech recognition, with typed and prompt fallbacks.
- A SwiftData database backed by SQLite on the device.
- Fictional seeded events for Maggie's day.
- Deterministic answer verification and human escalation.
- Separate confirmation, answer-decision, decision-check, help-request, and audit records.
- A caregiver-only prototype selected through a launch argument.
- An ordered Supabase migration, fictional seed, and pgTAP RLS tests under `supabase/`.
- Swift Testing coverage for confirmation, escalation, idempotency, timeline filtering, and decision auditing.
- Async service contracts ready for a remote implementation.
- Environment-based local, development, staging, and production configuration validation.
- Keychain-backed protected credential storage for future authenticated sessions.
- An authenticated-session codec and storage abstraction that routes production credentials through Keychain.
- On-device-only Apple speech recognition, with hosted voice providers scaffolded behind a secure session-broker contract.
- A hosted Supabase caregiver inbox with live handoff updates, availability-aware routing, bounded retries, staffed fallback, transfer history, caregiver actions, and notification-attempt records.
- Caregiver notification-endpoint registration and APNs provider code, with provider state kept separate from caregiver acknowledgement.

`LocalCompanionService` remains available for offline demos and tests. Configured development, staging, and production environments use `SupabaseCompanionService` for the hosted workflow.

### Milestone 6 status (November 25, 2026)

The resident-on-physical-iPhone/caregiver-on-simulator cross-device happy path has been manually verified. Help handoff and resident-visible status changes behaved as expected.

Milestone 6 is not yet complete. The remaining production gates are:

- Activate and verify the external one-minute retry Cron job.
- Enable the Apple Push Notifications capability and configure APNs credentials.
- Record hosted verification of provider rejection, retry exhaustion, staffed fallback, transfer-history preservation, and unauthorized-access denial.
- Run the complete Maggie-to-Erica flow with APNs enabled on physical devices.

## Resident experience

The runtime states correspond to the numbered views in `resident-screen.html`:

1. **Calm start** — the opening screen greets Maggie, explains where she is, starts a foreground listening session, and provides large prompt buttons.
2. **Listening** — as soon as speech is recognized, the live transcript replaces the sample quote from the HTML.
3. **Contextual answer** — a supported answer includes resident-facing detail, location when available, and confirmation provenance.
4. **Today so far** — a chronological timeline of completed, confirmed, resident-visible events.
5. **Confirmed decision** — only the HTML's “What Maggie sees” presentation is used.
6. **Human handoff** — internal checks remain in the data layer; Maggie sees only simple help status.
7. **Support status** — authorized recipients and substantiated delivery or acknowledgement state are shown.

The thought-process toggle from the showcase is intentionally absent from the resident app.

## Software design

```text
SwiftUI resident/caregiver views
             |
          AppModel
             |
      CompanionService
             |
   LocalCompanionService
             |
   SwiftData / local SQLite
             |
 ResidentRecord, EventRecord, ConfirmationRecord,
 DecisionRecord, DecisionCheckRecord, HelpRequestRecord,
 and AuditRecord
```

### UI and state ownership

`AppModel` is a main-actor `@Observable` coordinator. Its resident state is explicit:

```text
idle
  -> capturing
  -> resolving(question)
  -> answer(decision)
       or waiting(help request)
       or failure(message)

idle -> today -> idle
```

`SpeechController` owns microphone permission, the audio engine, speech recognition, and speech synthesis. Partial recognition updates the screen-2 transcript. A final transcript is submitted once to `AppModel`.

After conversational voice is detected, `SpeechEndpointDetector` tracks the most recent above-threshold audio. If a nonempty transcript exists and silence continues for 1.25 seconds, `SpeechController` ends capture and submits the recognized text automatically. Continued speech resets the silence interval. Apple finalization and the resident's “Done speaking” button remain supported fallbacks.

Resident views receive immutable DTOs such as `ResidentSnapshot`, `ResidentVisibleEvent`, `ResidentAnswer`, and `HelpRequestStatus`. They never query persisted records directly. `ResidentAnswer` deliberately excludes matched fact identifiers, verification reasons, and decision-check details; those remain in `StaffAnswerDecision` and persisted staff records.

### Local persistence

`PersistenceModels.swift` defines the SwiftData entities. `LocalCompanionService` creates the model container, seeds the fictional scenario on first launch, and maps persistence records into resident-safe DTOs.

The seeded day includes:

- Breakfast confirmed by Erica.
- Morning medication confirmed by the medication log.
- Garden time with Margaret confirmed by Erica.
- A video call with Beth confirmed by the call log.
- A lunch question confirmed by Erica.
- Maggie's current room location.
- Noon lunch with menu and dining-room detail.
- A draft, unconfirmed Beth visit for the handoff path.

Caregiver edits persist across launches. “Reset demo” deletes prototype records and recreates the canonical seed.

### Answer verification

Question resolution occurs in `LocalCompanionService`, not in SwiftUI.

Before returning a factual answer, the service:

1. Restricts records to Maggie's resident ID.
2. Classifies the supported question intent.
3. Rejects draft, revoked, hidden, and expired events.
4. Requires a separate confirmation record.
5. Rejects conflicting confirmed facts.
6. Requires completed events for “Today so far.”
7. Escalates clinical and urgent questions.
8. Records the decision and each verification check for staff/backend audit.

A resident answer contains approved wording, optional detail/location, and confirmation provenance. Internal check records and staff diagnostics are not rendered by resident views.

### Help requests

Help-request mutations use an idempotency UUID. Repeated submission with the same key returns the existing request instead of creating duplicates.

Request lifecycle and notification evidence remain distinct:

```text
created -> sent -> acknowledged -> closed
                  |
                failed
```

The resident UI does not interpret “sent” as “seen.”

## Project layout

| File | Responsibility |
| --- | --- |
| `ResidentViews.swift` | HTML-derived resident screens and transitions |
| `CaregiverViews.swift` | Prototype fact confirmation and request management |
| `AppModel.swift` | Observable application coordinator |
| `AppConfiguration.swift` | Environment validation, dependency factory, and Keychain credential storage |
| `SpeechController.swift` | Recognition, microphone, and spoken-answer support |
| `CompanionModels.swift` | View-safe contracts and enums |
| `PersistenceModels.swift` | SwiftData database entities |
| `CompanionService.swift` | Local repository, verification rules, seeds, and audit writes |
| `supabase/` | Canonical migrations, fictional seed data, local configuration, and pgTAP RLS tests |
| `supabase-schema.sql` | Legacy prototype reference; do not deploy |
| `AskMeCompanionTests.swift` | Backend behavior tests |
| `resident-screen.html` | Visual and interaction reference |

## Running the app

The default run mode is the resident experience.

To run caregiver mode, add these launch arguments to an Xcode scheme:

```text
-appMode caregiver
```

The caregiver mode is a prototype convenience. A production resident build must not expose caregiver controls and must use authenticated, role-scoped authorization.

The app requires microphone and speech-recognition permission. Listening occurs only while the app is open and in the foreground.

### Service configuration

The default service environment is `local`, which requires no Supabase values. Override it with the Xcode scheme environment variable `ASKME_SERVICE_ENVIRONMENT` using one of:

```text
local
development
staging
production
```

Remote environments also require `SUPABASE_URL` and `SUPABASE_ANON_KEY`. These may instead be supplied by generated Info.plist build settings named `AskMeServiceEnvironment`, `SupabaseURL`, and `SupabaseAnonKey`. Do not commit real values to source control.

Milestone 1 validates remote configuration but intentionally displays a configuration message rather than creating a remote service. `SupabaseCompanionService` is introduced in Milestone 4, after the identity, RLS, and server-owned API work is complete.

### Voice configuration

The default voice provider is `appleOnDevice`. Speech requests require on-device recognition support and do not fall back to sending captured audio over the network. Typed questions and prompt buttons remain available when the device or locale does not support local recognition.

Hosted voice providers are scaffolded but are not active runtime implementations. Select one only in a development scheme with `ASKME_VOICE_PROVIDER`:

```text
appleOnDevice
openAILive
amazonNovaSonic
```

`openAILive` and `amazonNovaSonic` also require `VOICE_SESSION_BROKER_URL`, pointing to an authenticated HTTPS backend such as a Supabase Edge Function. The broker—not the iOS app—owns provider API keys or AWS credentials and returns only a short-lived session descriptor. Resident answers must still come from the server-owned verified-answer functions.

## Testing

The Swift Testing target covers:

- Confirmed lunch and provenance.
- Unconfirmed visit escalation.
- Clinical-question escalation.
- Help-request idempotency.
- Caregiver confirmation and audit creation.
- Revoked-fact rejection.
- Timeline filtering and chronological order.
- Separation of notification sending and acknowledgement.
- Resident DTO privacy boundaries.
- Local and remote environment configuration validation.
- Authenticated-session storage and removal through the credential-store contract.

Use Xcode's `AskMeCompanionTests` scheme with an iOS simulator destination to run the suite. The current suite contains 18 tests, including three speech-endpoint timing tests and hosted voice configuration checks.

Manual Milestone 6 verification completed on November 25, 2026: the resident app ran on a physical iPhone while the caregiver app ran in the simulator, and the cross-device handoff behavior and resident-visible status updates worked as expected. This verifies the happy path, but does not replace the remaining APNs, failure/retry, fallback, transfer-history, and authorization gates.

## Supabase migration

### Applying the schema

Do not paste `supabase-schema.sql`; it is retained only as a legacy prototype reference. The canonical schema is `supabase/migrations/20261029000100_initial_secure_schema.sql` and should be applied through the migration workflow:

```sh
supabase start
supabase db reset
supabase test db
```

After the local migration and 50 RLS assertions pass, link and deploy to a disposable development Supabase project:

```sh
supabase login
supabase link --project-ref YOUR_PROJECT_REF
supabase db push --dry-run
supabase db push
```

Keep migrations in version control. Put fictional inserts in `supabase/seed.sql`, not in the schema migration.

### Security gate

The canonical migration now includes the identity/access model, least-privilege table grants, 23 RLS policies, a caregiver-only raw event path, and a column-limited `resident_visible_events` view. Resident-device access requires both an active access grant and an active device registration. Revoked, expired, suspended, lost, unrelated, and wrong-role identities are denied by the policy model.

Before the iOS app reads hosted data:

1. Run all 50 pgTAP allow-and-deny assertions with `supabase test db`.
2. Apply the migration only to a disposable development project first.
3. Provision real Supabase Auth identities and device registrations through a trusted administrative process.
4. Build the server-owned snapshot, answer, and help-request functions from Milestone 3.
5. Perform an application-level security test using the same publishable-key client that the iOS app will use.

Never embed the database password, secret key, or `service_role` key in the app. The app may use the project's publishable key only when RLS policies correctly protect every exposed table.

## Connecting the iOS app to Supabase

### 1. Add the Swift package

In Xcode, add:

```text
https://github.com/supabase/supabase-swift
```

Add the `Supabase` product to the application target.

### 2. Configure the client

Store the project URL and publishable key in development configuration values rather than source control. Construct one shared client:

```swift
import Foundation
import Supabase

struct SupabaseConfiguration {
    let projectURL: URL
    let publishableKey: String
}

func makeSupabaseClient(configuration: SupabaseConfiguration) -> SupabaseClient {
    SupabaseClient(
        supabaseURL: configuration.projectURL,
        supabaseKey: configuration.publishableKey
    )
}
```

A publishable key identifies the project; authorization still comes from the signed-in user's JWT and PostgreSQL RLS.

### 3. Add Supabase DTOs

Remote DTO property names must match the PostgreSQL response, either through snake-case properties or explicit `CodingKeys`:

```swift
struct SupabaseEventDTO: Decodable, Sendable {
    let id: UUID
    let residentID: UUID
    let eventType: String
    let startsAt: Date
    let endsAt: Date
    let residentSummary: String
    let residentDetail: String?
    let location: String?
    let state: String
    let validUntil: Date
    let residentVisible: Bool
    let completed: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case residentID = "resident_id"
        case eventType = "event_type"
        case startsAt = "starts_at"
        case endsAt = "ends_at"
        case residentSummary = "resident_summary"
        case residentDetail = "resident_detail"
        case location
        case state
        case validUntil = "valid_until"
        case residentVisible = "resident_visible"
        case completed
    }
}
```

### 4. Implement a remote repository

Do not query Supabase directly from a SwiftUI view. Add a `SupabaseCompanionService` conforming to `CompanionService`, or split the current service into repository and decision-service protocols.

A basic authenticated event read looks like:

```swift
let events: [SupabaseEventDTO] = try await client
    .from("events")
    .select()
    .eq("resident_id", value: residentID)
    .eq("resident_visible", value: true)
    .order("starts_at")
    .execute()
    .value
```

`CompanionService` uses `async throws` for both local and future remote implementations. `AppModel` starts these operations from main-actor tasks so SwiftUI state remains isolated to the main actor.

### 5. Keep verification server-side

The final production flow should not download all events and decide what is trustworthy on the phone. Expose authenticated database functions or Supabase Edge Functions for:

- `get_resident_snapshot`
- `ask_question`
- `create_help_request`
- `get_help_request_status`

Those functions should execute the same confirmation, freshness, visibility, conflict, and authorization checks currently implemented locally. The resident response should exclude `decision_checks` and staff-only reason details.

### 6. Use SwiftData as an offline cache

Once remote access exists:

1. Fetch a verified snapshot or answer from the server.
2. Decode the response into Supabase DTOs.
3. Map DTOs into the existing resident-safe models.
4. Cache the last verified snapshot in SwiftData.
5. Display its `dataAsOf` time when offline.
6. Never promote an unverified cached draft into a confirmed answer.

A practical dependency setup is:

```text
Development previews/tests -> LocalCompanionService(inMemory: true)
Offline/demo app          -> LocalCompanionService()
Connected staging app     -> SupabaseCompanionService + SwiftData cache
```

## Deferred production work

- Authentication and resident-device provisioning.
- Tested RLS policies and Data API grants.
- Server-side answer and handoff functions.
- APNs or another notification provider.
- Recipient acknowledgement and staffed fallback queues.
- Consent, retention, backup, and incident-response policies.
- Live location and ETA.
- Ambient/background listening.
- Medical interpretation or emergency triage.
