# Supabase database development

This directory contains the ordered database migration, fictional seed data, pgTAP security tests, and the first server-owned answer-service slice for Milestones 2 and 3.

## Milestone 8 conversation routing

The `continue-resident-conversation` Edge Function uses the server-side OpenAI key only to classify a resident turn as chat, clarification, or an allowlisted information request. It does not receive a resident ID, SQL, or direct database query from the model. Information and urgent routes are completed through the existing `ask-resident-question` service.

Configure the function secrets with the Supabase CLI or Dashboard:

```sh
supabase secrets set OPENAI_API_KEY='your-key'
supabase secrets set OPENAI_MODEL='gpt-6-luna'
```

`OPENAI_MODEL` is optional and defaults to `gpt-6-luna`. The iOS app must not contain this key. Apple on-device speech recognition and synthesis remain the default audio path; the conversation model is text-only to keep pilot cost and latency controlled.

The policy suite contains 90 allow-and-deny assertions, including resident-device, caregiver, family, administrator, revoked, expired, unrelated, invitation lifecycle, account deactivation, notification endpoint privacy, targeted help-request transfer, private event-photo storage, and server-owned-record boundaries.

The suite is designed to run against either local Supabase with `supabase test db --local` or the explicitly linked development project with `supabase test db --linked`. It assumes the `postgres` role only for test fixture setup, then switches to the application roles for every policy assertion.

The fictional seed contains Maggie's resident and timeline records only. Development device identities must be created through Supabase Auth and then granted `resident_device` access with an active `registered_devices` row. Direct inserts into `auth.users` are intentionally avoided because they do not create a usable phone session.

## Development account provisioning

Development identities are created through the Supabase Auth Admin API, never by a migration. Copy the placeholder file and keep the populated copy untracked:

```sh
cp .env.development.example .env.development.local
```

Generate different strong passwords for Maggie and Erica, fill in the development project values, and run:

```sh
node scripts/provision-development-accounts.mjs
```

The script is idempotent. It creates or updates the two Auth users, restores their least-privilege resident grants, registers Maggie's device hash, rotates the passwords, and globally revokes existing sessions. It never prints credentials. Both apps must sign in again afterward. Store the rotated credentials in a password manager; `.env.development.local` is intentionally excluded from source control.

For optional automatic sign-in during Debug development, copy only `ASKME_DEVICE_EMAIL` and `ASKME_DEVICE_PASSWORD` into a private, per-user Xcode scheme. Shared schemes and test plans must not contain them. Release builds ignore both variables.

After producing a Release app, scan the assembled product before distribution:

```sh
CONFIGURATION=Release \
TARGET_BUILD_DIR=/path/to/products \
WRAPPER_NAME=AskMeCompanion.app \
EXECUTABLE_NAME=AskMeCompanion \
scripts/verify-release-secrets.sh
```

Run the linked authorization suite after every credential or access remediation:

```sh
supabase test db --linked
```

Record the date, linked project reference, assertion count, and pass/fail result without recording credentials or tokens.

### Latest hosted hardening verification

- Date: 2026-11-23
- Development project: `nusyutdixfpfaiprvxow`
- Command: `supabase test db --linked`
- Result: PASS — 90 assertions

The hosted suite includes the five targeted-transfer assertions from migration `20261124000100_targeted_help_request_transfer.sql`.
- Hosted smoke check: rotated Maggie resident flow PASS; rotated Erica caregiver flow PASS
- Credential hygiene check: PASS

## Milestone 3 Edge Functions

- `get-resident-snapshot` returns Maggie's resident-safe profile and confirmed completed events.
- `ask-resident-question` evaluates supported questions and persists the internal decision and checks.
- `create-help-request` creates an idempotent help handoff.
- `get-help-request-status` returns resident-safe lifecycle state.
- `upload-event-photo` accepts authorized caregiver uploads only after validating resident-scoped capability and active photo consent, then creates an auditable media authorization for the private object.

Help delivery uses the existing `help_recipients` and `notification_attempts`
records. Configure an authenticated HTTPS provider webhook before deployment:

```sh
supabase secrets set HELP_NOTIFICATION_WEBHOOK_URL=https://notifications.example.com/help
supabase secrets set HELP_NOTIFICATION_WEBHOOK_TOKEN=replace-with-a-provider-token
```

The webhook must return 2xx only after accepting the notification. It may return
an `X-Provider-Message-ID` header for auditing. Provider acceptance advances the
request to `sent`; it does not imply caregiver acknowledgement. Failed attempts
are recorded, and repeating the same request idempotency key retries each
recipient up to three times.

## Milestone 6 caregiver delivery

The caregiver inbox is the durable delivery channel. The iOS caregiver screens
subscribe to resident-filtered Supabase Realtime changes and refetch protected
records automatically, so a manual reload is not required. Provider acceptance
remains separate from a caregiver acknowledgement.

Milestone 6 adds caregiver availability, a resident-scoped fallback queue,
action-specific acknowledge/respond/transfer/close functions, protected APNs
endpoint registration, and a scheduled retry function. Lock-screen messages are
generic and never include the resident's question.

The webhook adapter remains available for development. To enable APNs after the
app has the Push Notifications entitlement and paid signing credentials, set:

```sh
supabase secrets set APNS_KEY_ID=YOUR_KEY_ID
supabase secrets set APNS_TEAM_ID=YOUR_TEAM_ID
supabase secrets set APNS_BUNDLE_ID=com.example.AskMeCompanion
supabase secrets set APNS_PRIVATE_KEY="$(cat /secure/path/AuthKey.p8)"
supabase secrets set APNS_ENVIRONMENT=sandbox
```

Create a high-entropy scheduler secret, store it as
`HELP_RETRY_CRON_SECRET`, and configure Supabase Cron to POST once per minute to
`/functions/v1/retry-help-notifications` with
`Authorization: Bearer <HELP_RETRY_CRON_SECRET>`. Use `production` for
`APNS_ENVIRONMENT` only for distribution-signed builds.

Resident-facing functions resolve the resident from an active device grant. Administrative queries explicitly filter by that resident, while resident-readable data continues through RLS. Service credentials stay inside the function runtime.

Run the pure decision tests with:

```sh
node --experimental-strip-types --test supabase/functions/tests/decision.test.ts
```

## Local verification

Docker Desktop must be running. From the repository root:

```sh
supabase start
supabase db reset
supabase test db
```

`supabase db reset` is destructive to the local Supabase database. It does not reset a linked hosted project.

## Hosted development project

Review the migration and test output before linking a project. Then use:

```sh
supabase link --project-ref YOUR_DEVELOPMENT_PROJECT_REF
supabase db push --dry-run
supabase db push
```

Do not push this migration directly to production first. Do not put a service-role or secret key in the iOS app. The iOS app should eventually use a publishable key, a signed-in session, and the least-privilege RLS paths defined here.

## Access model

- Resident devices require both an active `resident_access` grant and an active `registered_devices` row.
- Resident devices cannot select from raw `events`; they use `resident_visible_events`.
- Caregivers and admins can read full records only for residents covered by an active, unexpired grant.
- Family access does not imply caregiver access.
- Revoked, expired, suspended, lost, and unrelated identities receive no resident data.
- Answer decisions, notification attempts, help routing, and audit writes are server-owned.
- The service role bypasses RLS and must remain only in trusted backend infrastructure.

## Account invitations and recovery

- Creating an Auth account creates a profile but grants no resident access.
- An access administrator creates a resident-scoped invitation in the app and securely shares the one-time token. Only its SHA-256 hash is stored.
- Invitation acceptance requires a signed-in account whose verified email matches the invitation. Resident-device invitations also register the device identifier hash.
- Administrators can suspend, resume, or revoke grants and revoke unused invitations. Users can deactivate their own account access.
- The current invitation delivery path is manual sharing; no transactional email provider is required.
- Password recovery uses Supabase's email OTP verification. Configure the project's recovery email template to include `{{ .Token }}` so the user can enter the code in the app. Recovery changes credentials only and never adds resident access.
