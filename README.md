# Ask Me Companion

Ask Me Companion is a SwiftUI iOS care companion for residents and their authorized caregivers. A resident can ask questions by voice or text, see a verified view of the day, and ask an authorized caregiver for help when the system cannot safely answer. Caregivers manage confirmed facts, event lifecycles, access, and help requests.

The app is designed around a safety boundary: resident-facing factual answers come from confirmed, resident-visible data. The Milestone 8 conversation layer can recognize whether a turn is ordinary conversation, a clarification, or a request for specific information, but it does not receive database access or decide what private facts are safe to disclose.

## Current status

- SwiftUI resident and caregiver experiences are implemented in one iOS application.
- Local demo mode uses fictional data and `LocalCompanionService`.
- Remote development, staging, and production modes use Supabase Auth, Edge Functions, PostgREST, Realtime, Storage, and row-level security.
- Apple on-device speech recognition and synthesis are the default audio path.
- Milestone 8 conversation routing is scaffolded through the `continue-resident-conversation` Edge Function and the app's `Milestone8Conversation.swift` coordinator.
- Pilot-readiness and production gates from Milestone 7 remain tracked in [`milestones-4.5-6-7-remaining-plan.md`](milestones-4.5-6-7-remaining-plan.md).

## Architecture

```text
SwiftUI resident/caregiver views
              |
           AppModel
              |
       CompanionService
        /             \
LocalCompanionService  SupabaseCompanionService
        |                       |
 SwiftData/SQLite       URLSession + Keychain
                                |
                   Supabase Auth and Edge Functions
                   PostgREST, Realtime, Storage
                                |
                         PostgreSQL + RLS
```

The conversation path is intentionally narrow:

1. The app sends a resident turn to `continue-resident-conversation`.
2. The server-side LLM classifies the turn as chat, clarification, or an allowlisted information route.
3. Information routes use the existing resident-safe answer service and verified data.
4. The LLM never receives a resident ID, SQL, service-role credential, or unrestricted database response.

The default conversation model is `gpt-6-luna`, configured server-side to keep the pilot's cost and latency controlled. The OpenAI key is never included in the iOS app.

## Repository layout

| Path | Purpose |
| --- | --- |
| `AskMeCompanion/` | SwiftUI application source, local persistence, speech, service adapters, and UI reference material |
| `AskMeCompanionTests/` | Swift Testing unit and service-contract tests |
| `AskMeCompanionUITests/` | XCUIAutomation coverage for resident and caregiver flows |
| `supabase/functions/` | Server-owned Edge Functions, shared authorization, decision, conversation, and delivery code |
| `supabase/migrations/` | Ordered PostgreSQL schema, RLS, RPC, audit, and lifecycle migrations |
| `supabase/README.md` | Supabase setup, account provisioning, secrets, database tests, and deployment notes |
| `ARCHITECTURE.md` | Detailed API, authorization, data model, and runtime architecture reference |
| `milestones-4.5-6-7-remaining-plan.md` | Remaining production, pilot, and milestone gates |
| `milestone-7-in-app-question-suite-plan.md` | In-app question-suite and verification plan |
| `scripts/` | Development account provisioning and release credential-hygiene checks |

## Requirements

- Xcode with an iOS simulator or supported physical iPhone
- Docker Desktop for local Supabase
- Supabase CLI for local database and Edge Function development
- A Supabase development project for remote mode

## Run the app locally

Open [`AskMeCompanion.xcodeproj`](AskMeCompanion.xcodeproj) in Xcode and run the `AskMeCompanion` scheme. The default environment is `local`, which uses fictional data and does not require Supabase credentials.

To open caregiver mode during development, add this launch argument to the scheme:

```text
-appMode caregiver
```

The app uses typed questions and prompt buttons as fallbacks when microphone or speech recognition is unavailable. Listening is foreground-only.

For a remote environment, set the following scheme variables without committing them:

```text
ASKME_SERVICE_ENVIRONMENT=development
SUPABASE_URL=https://<project-ref>.supabase.co
SUPABASE_ANON_KEY=<publishable-key>
```

Debug-only automatic sign-in can additionally use `ASKME_DEVICE_EMAIL` and `ASKME_DEVICE_PASSWORD`. Keep those values in a private per-user Xcode scheme or `.env.development.local`; never put them in shared project files.

## Run Supabase locally

Docker Desktop must be running. From the repository root:

```sh
supabase start
supabase db reset
supabase test db
```

`supabase db reset` replaces the local database with the repository migrations and seed data. It does not reset a linked hosted project.

To serve the conversation function locally:

```sh
supabase functions serve continue-resident-conversation --no-verify-jwt
```

For the complete Supabase setup, development-account provisioning, hosted deployment, Edge Function secrets, and database verification commands, see [`supabase/README.md`](supabase/README.md).

## LLM and voice configuration

Set the OpenAI key only as a Supabase Edge Function secret:

```sh
supabase secrets set OPENAI_API_KEY='your-key'
supabase secrets set OPENAI_MODEL='gpt-6-luna'
```

The model receives only the conversation turn and constrained routing instructions. It does not replace the resident-safe answer service. Audio remains on-device by default through Apple Speech and `AVSpeechSynthesizer`; hosted realtime audio providers are optional scaffolding and are not required for normal conversation routing.

## Testing

Use Xcode's Test action with the `AskMeCompanion.xctestplan` test plan for Swift and UI tests. Supabase database and function tests are documented in [`supabase/README.md`](supabase/README.md), including:

```sh
supabase test db --local
node --experimental-strip-types --test supabase/functions/tests/decision.test.ts
```

Before sharing a Release build, run the repository's credential-hygiene checks and confirm that no development credentials, service-role keys, or OpenAI secrets are bundled in the app.

## Security and privacy expectations

- Use fictional or explicitly approved development data.
- Do not commit `.env.development.local`, passwords, service-role keys, or provider secrets.
- Keep service credentials inside Supabase trusted infrastructure.
- Treat the caregiver inbox as the durable help channel; provider acceptance is not caregiver acknowledgement.
- Keep resident answers limited to confirmed, authorized, resident-visible records.
- Complete the remaining security, backup, physical-device, and supervised-pilot gates before production use.

For the detailed system contract, see [`ARCHITECTURE.md`](ARCHITECTURE.md). For the app-level resident and caregiver behavior description, see [`AskMeCompanion/README.md`](AskMeCompanion/README.md).
