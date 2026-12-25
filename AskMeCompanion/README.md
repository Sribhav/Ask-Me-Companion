# Ask Me Companion

Ask Me Companion is a SwiftUI prototype for a resident-facing care companion. It lets Maggie ask a question by speaking, displays only answers supported by confirmed care data, presents a verified timeline of her day, and hands unanswered questions to authorized people.

The project is deliberately split into two experiences:

- **Resident mode** is calming, voice-first, and contains no internal decision trace.
- **Caregiver mode** manages fictional facts, confirmations, help requests, and audit activity.

Use only fictional or explicitly approved development data. Remote authentication, role-scoped authorization, resident-device registration, consent controls, and durable in-app handoff are implemented, but production retention, backup, incident-response, APNs certification, and supervised-pilot gates remain open.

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
- Keychain-backed protected credential storage for authenticated sessions.
- An authenticated-session codec and storage abstraction that routes production credentials through Keychain.
- On-device-only Apple speech recognition, with hosted voice providers scaffolded behind a secure session-broker contract.
- A hosted Supabase caregiver inbox with live handoff updates, availability-aware routing, bounded retries, staffed fallback, transfer history, caregiver actions, and notification-attempt records.
- Caregiver notification-endpoint registration and APNs provider code, with provider state kept separate from caregiver acknowledgement.
- Supabase Auth sign-in, Keychain session persistence, resident-device registration, administrator-managed access grants, and capability-scoped caregiver actions.
- Administrator-controlled, separately revocable consent for caregiver event-photo uploads and resident image-identification questions.
- Consent-checked caregiver event-photo upload to private Supabase Storage.
- An opt-in resident camera flow for “What is this?” that classifies on-device, keeps the captured image in memory, and falls back to a caregiver for people, medicine, health-related content, uncertainty, or processing failure.
- Deterministic resident support for meal, medication, call, hydration, symptom, wake-time, location, date/time, schedule, visit, activity, appointment, personal-item, sleep-observation, daily-care, and image questions.

`LocalCompanionService` remains available for offline demos and tests. Configured development, staging, and production environments use `SupabaseCompanionService` for the hosted workflow.

### Milestone 6 status (December 4, 2026)

The resident-on-physical-iPhone/caregiver-on-simulator cross-device happy path has been manually verified. Help handoff and resident-visible status changes behaved as expected.

Milestone 6 is not yet complete. The remaining production gates are:

- Activate and verify the external one-minute retry Cron job.
- Enable the Apple Push Notifications capability and configure APNs credentials.
- Complete and record the remaining hosted provider-rejection, retry-exhaustion, staffed-fallback, transfer-history, and unauthorized-access production gates.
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
        /           \
LocalCompanionService   SupabaseCompanionService
        |                    |
SwiftData / SQLite      URLSession + Keychain
                             |
                 Supabase Auth, Edge Functions,
                 PostgREST, Realtime, and Storage
                             |
                 PostgreSQL + RLS + audit records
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
| `SupabaseCompanionService.swift` | Authenticated hosted service, Edge Function/PostgREST calls, Realtime updates, access administration, consent, and photo upload |
| `ImageQuestionAnalyzer.swift` | On-device, safety-filtered image identification |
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

### Notification delivery configuration

The default notification delivery mode is `inAppOnly`. Caregiver help requests continue to appear through the durable inbox and Supabase Realtime updates, but the app does not request notification permission or register with APNs.

APNs remains implemented but is opt-in until the required Apple signing and provider credentials are available. Enable it only in an appropriately configured environment with:

```text
ASKME_NOTIFICATION_DELIVERY=apns
```

The equivalent Info.plist key is `AskMeNotificationDelivery`. Supported values are `inAppOnly` and `apns`. Provider acceptance remains separate from caregiver acknowledgement.

Remote environments construct `SupabaseCompanionService`. The service signs in through Supabase Auth, stores the refreshable session in Keychain, calls the server-owned resident functions, uses PostgREST for authorized caregiver operations, and subscribes to caregiver changes through Supabase Realtime.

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

Use Xcode's `AskMeCompanion` scheme and test plan with an iOS simulator destination to run the suite. The active plan contains 84 tests: 81 Swift tests plus three XCUIAutomation critical paths for a resident confirmed answer, the Today timeline, and caregiver navigation to the Shift coverage tab. The Swift tests include speech-endpoint timing, hosted voice configuration, failure mapping, notification-delivery configuration, deterministic Supabase contract fixtures for Auth, Edge Functions, PostgREST, RPCs, legacy timestamps and statuses, expired sessions, malformed responses, fault injection for offline cached snapshots, timeouts, database outages, repeated help actions, background interruption, and deterministic resident-question safety coverage.

The UI-test target builds and is discovered by Xcode. On December 6, 2026, execution remained blocked by the existing simulator test-runner hang on both iPhone 18 Pro and iPhone 17 destinations; the runs were stopped after bounded waits. Treat these tests as implemented but not yet execution-verified until the runner issue is eliminated.

The hosted decision-rule suite contains 22 tests. Hydration requests use a caregiver safety fallback, and next-event questions select the earliest safe confirmed future event. Both paths were deployed and verified with Maggie's hosted development account on December 2, 2026.

Manual Milestone 6 verification completed on November 25, 2026: the resident app ran on a physical iPhone while the caregiver app ran in the simulator, and the cross-device handoff behavior and resident-visible status updates worked as expected. This verifies the happy path, but does not replace the remaining APNs, failure/retry, fallback, transfer-history, and authorization gates.

## Supabase migration

### Applying the schema

Do not paste `supabase-schema.sql`; it is retained only as a legacy prototype reference. The canonical schema is `supabase/migrations/20261029000100_initial_secure_schema.sql` and should be applied through the migration workflow:

```sh
supabase start
supabase db reset
supabase test db
```

After the local migration and 98 database assertions pass, link and deploy to a disposable development Supabase project:

```sh
supabase login
supabase link --project-ref YOUR_PROJECT_REF
supabase db push --dry-run
supabase db push
```

Keep migrations in version control. Put fictional inserts in `supabase/seed.sql`, not in the schema migration.

### Bootstrapping the first administrator

Create the administrator as a Supabase Auth user first. Then, from a trusted service-role process or the Supabase SQL editor, call the service-role-only bootstrap function once for that resident:

```sql
select public.bootstrap_first_resident_administrator(
    'RESIDENT_UUID',
    'AUTH_USER_UUID',
    'Administrator display name'
);
```

The function refuses to run when an active administrator already exists. After bootstrap, use the in-app invitation workflow to add or replace administrators. Never expose this function or the `service_role` key to the iOS app.

Event-photo permission and AI image-question permission are separate consent records. An administrator must record each permission independently. When image-question permission is active, the resident can explicitly open the camera and ask “What is this?” Vision classification runs on-device; the captured image is held only in memory and is not uploaded or saved. Only high-confidence, non-sensitive object labels are presented. People, medicine, health-related labels, uncertainty, and processing failures use the caregiver fallback.

### Security gate

The canonical migration now includes the identity/access model, least-privilege table grants, 23 RLS policies, a caregiver-only raw event path, and a column-limited `resident_visible_events` view. Resident-device access requires both an active access grant and an active device registration. Revoked, expired, suspended, lost, unrelated, and wrong-role identities are denied by the policy model.

To reproduce the hosted security gate in a new environment:

1. Run all 98 pgTAP allow-and-deny assertions with `supabase test db`.
2. Apply the migration only to a disposable development project first.
3. Provision real Supabase Auth identities and device registrations through a trusted administrative process.
4. Deploy the repository's server-owned snapshot, answer, and help-request Edge Functions.
5. Perform application-level allow-and-deny tests using the same publishable-key client that the iOS app uses.

Never embed the database password, secret key, or `service_role` key in the app. The app may use the project's publishable key only when RLS policies correctly protect every exposed table.

## Connecting the iOS app to Supabase

The hosted client is already implemented in `SupabaseCompanionService`; the project does not depend on `supabase-swift`. It uses `URLSession` for Supabase Auth, Edge Functions, PostgREST, Storage, and the Realtime WebSocket connection.

### Configure and authenticate

1. Set `ASKME_SERVICE_ENVIRONMENT` to `development`, `staging`, or `production`.
2. Supply `SUPABASE_URL` and `SUPABASE_ANON_KEY` through the scheme or generated Info.plist settings. Never commit the values.
3. Sign in with a provisioned Supabase Auth account. The access and refresh tokens are stored in Keychain and refreshed by the hosted service.
4. For resident mode, use an account with an active `resident_device` access grant and active device registration. Caregiver and administrator accounts require an active, accepted, unexpired resident access grant with the capability needed for each action.

The publishable key identifies the project; the signed-in user's JWT and PostgreSQL RLS authorize access. The database password, secret key, and `service_role` key must never be placed in the app.

### Hosted resident flow

Resident views never query tables or make trust decisions directly. `SupabaseCompanionService` calls these authenticated Edge Functions:

- `get-resident-snapshot`
- `ask-resident-question`
- `create-help-request`
- `get-help-request-status`

The server applies resident scope, confirmation, freshness, visibility, conflict, and authorization rules, persists the decision trail, and returns resident-safe DTOs without staff-only checks or reasons. The last verified snapshot is cached locally with its `dataAsOf` value; an offline cache is marked stale and cannot turn an unverified draft into a confirmed answer.

### Hosted caregiver flow

The caregiver experience uses capability-scoped PostgREST operations and Realtime updates for facts, confirmations, help requests, acknowledgement, response, transfer history, delivery attempts, access grants, and consent. The durable inbox remains the source of truth even when APNs is disabled.

An administrator can independently enable or revoke:

- Event-photo upload consent. The server checks active consent again before storing a caregiver-selected image in private Supabase Storage.
- Resident image-question consent. The resident must explicitly open the camera; classification runs on-device and the captured image is not uploaded or saved.

The first administrator must still be bootstrapped from a trusted service-role environment as described above. All later access administration occurs through authenticated, capability-checked application paths.

### Service selection

```text
Development previews/tests -> LocalCompanionService(inMemory: true)
Offline demo               -> LocalCompanionService()
Connected environments     -> SupabaseCompanionService + verified snapshot cache
```

## Remaining production work

- Activate and verify the external one-minute retry Cron job.
- Join/configure the paid Apple Developer path, enable the APNs capability, install provider credentials, and run physical-device delivery tests.
- Complete the hosted provider-rejection, retry-exhaustion, staffed-fallback, transfer-history, and unauthorized-access production evidence matrix.
- Complete formal Dynamic Type, VoiceOver, and sufficient-contrast audits plus UI/integration automation across resident flows.
- Complete security review, retention rules, backup/restore rehearsal, incident-response procedures, and supervised-pilot approval.
- Live location and ETA; current person-location answers intentionally report only the latest authorized update and its timestamp.
- Ambient/background listening.
- Medical interpretation or emergency triage.
