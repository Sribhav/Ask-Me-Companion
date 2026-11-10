# Supabase database development

This directory contains the ordered database migration, fictional seed data, pgTAP security tests, and the first server-owned answer-service slice for Milestones 2 and 3.

The policy suite contains 50 allow-and-deny assertions covering all 23 RLS policies, including resident-device, caregiver, family, administrator, revoked, expired, unrelated, and server-owned-record boundaries.

The suite is designed to run against either local Supabase with `supabase test db --local` or the explicitly linked development project with `supabase test db --linked`. It assumes the `postgres` role only for test fixture setup, then switches to the application roles for every policy assertion.

The fictional seed contains Maggie's resident and timeline records only. Development device identities must be created through Supabase Auth and then granted `resident_device` access with an active `registered_devices` row. Direct inserts into `auth.users` are intentionally avoided because they do not create a usable phone session.

## Milestone 3 Edge Functions

- `get-resident-snapshot` returns Maggie's resident-safe profile and confirmed completed events.
- `ask-resident-question` evaluates supported questions and persists the internal decision and checks.
- `create-help-request` creates an idempotent help handoff.
- `get-help-request-status` returns resident-safe lifecycle state.

All four functions resolve the resident from an active device grant. Administrative queries explicitly filter by that resident, while resident-readable data continues through RLS. Service credentials stay inside the function runtime.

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
