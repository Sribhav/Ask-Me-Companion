# Ask Me Companion Production Implementation Package

## Purpose

This package defines the work required to move the current Ask Me Companion prototype from local SwiftData fixtures to a secure, testable resident-and-caregiver system backed by Supabase.

It combines the remaining requirements from:

- `ios-resident-app-package.md`
- `caregiver-data-handoff-package.md`
- The behavior already implemented in the current SwiftUI app

The resident experience remains intentionally simple. Maggie sees confirmed answers, today's confirmed events, and truthful help-request status. Verification rules, provenance, conflicts, routing, and audit details remain in the backend or caregiver-only surfaces.

## Current Baseline

The repository already includes:

- Resident views based on `resident-screen.html`
- Speech recognition with a typed fallback
- Read-aloud answers
- Explicit resident UI states
- A SwiftData-backed local implementation of `CompanionService`
- Fictional seed events
- Local confirmation, decision, decision-check, help-request, and audit records
- Deterministic local handling for drafts, revocation, expiration, conflicts, clinical questions, and missing information
- A prototype caregiver mode
- A starter Supabase PostgreSQL schema with RLS enabled and no permissive policies
- Initial unit tests for core decision and request behavior

The local service remains the development fallback until the Supabase path passes its security and contract tests.

## Target Architecture

```text
Resident SwiftUI app
        |
        | authenticated HTTPS
        v
Supabase Edge Functions
  - get resident snapshot
  - answer resident question
  - create help request
  - get help request status
        |
        v
Supabase Postgres + RLS
  - residents and access grants
  - events and confirmations
  - decisions and decision checks
  - help requests and recipients
  - notification attempts
  - audit entries
        |
        +----> Server notification worker/APNs
        |
        +----> Authenticated caregiver client
```

The resident app must not query sensitive staff records directly or independently determine whether an event is safe to present. Edge Functions return a resident-safe response. Internal reasons and matched record identifiers are stored for authorized caregivers and audit review only.

## Delivery Principles

1. Preserve the existing local mode throughout implementation.
2. Introduce backend features behind explicit environment configuration.
3. Deny access by default and prove both allowed and denied cases.
4. Make every write idempotent where retries are possible.
5. Keep notification delivery distinct from caregiver acknowledgement.
6. Never turn missing, stale, conflicting, or unconfirmed information into a confident resident answer.
7. Do not expose backend reasoning or staff-only metadata in resident responses.

## Milestone 1: Stabilize Contracts and Configuration

**Status: Complete and verified on October 28, 2026.** The local and remote configuration contracts build, the resident-safe transport boundary is separated from staff-only decision data, authenticated sessions route through Keychain-backed storage, and all 13 unit and contract tests pass on an iPhone 17 simulator. The networked `SupabaseCompanionService` remains correctly assigned to Milestone 4.

### Implementation

- Convert `CompanionService` operations that may use the network to `async` APIs.
- Define shared resident-safe transport models:
  - `ResidentSnapshot`
  - `ResidentVisibleEvent`
  - `ResidentAnswer`
  - `HelpRequestReceipt`
  - `HelpRequestStatus`
  - `ServiceFreshness`
- Define staff-only models separately from resident transport models.
- Ensure `ResidentAnswer` contains only the answer, source attribution safe for Maggie, timestamp/freshness, and the next available action.
- Keep decision reasons, rule checks, and matched database IDs out of resident DTOs.
- Add environment configuration for:
  - Local development service
  - Supabase development project
  - Staging project
  - Production project
- Load Supabase URL and public anon key from build configuration rather than hardcoding them in Swift.
- Store authenticated sessions in the platform's protected credential storage.
- Add dependency injection so previews and tests continue to use deterministic fixtures.

### Verification gate

- The app builds in local and Supabase configurations.
- Existing local unit tests remain passing.
- Resident DTO encoding/decoding tests prove internal decision fields are absent.
- Invalid or missing configuration produces a clear development error and no crash.

## Milestone 2: Complete the Supabase Data and Security Model

**Status: Complete and verified on October 30, 2026.** The ordered migration defines identities, device registration, resident grants, optimistic event revisions, confirmation history, notification attempts, consent/media authorization, constraints, indexes, least-privilege grants, a resident-safe event projection, and 23 RLS policies. The migration and idempotent seed apply cleanly to local Supabase on PostgreSQL 17, producing 16 application tables/views, three fictional events, and three automatic event revisions. The migration is also deployed to the linked disposable Supabase development project. All 50 pgTAP allow-and-deny assertions pass against both local and linked databases, including profile and device isolation, resident and caregiver boundaries, event and confirmation writes, server-owned records, help routing, consent and media administration, revoked and expired access, and cross-resident denial.

### Schema work

- Turn the starter schema into ordered migrations.
- Add identity and access tables linking Supabase Auth users and registered devices to residents.
- Add caregiver roles and resident-specific grants.
- Add event versioning or optimistic concurrency data for competing edits.
- Add fields needed for correction, cancellation, expiration, timezone, provenance, and confirmation history.
- Add notification attempt and delivery-state records separate from help-request state.
- Add consent and authorization records for photos and other restricted data.
- Add indexes for resident timeline, current confirmation, request status, and audit queries.
- Add database constraints for valid state transitions and required timestamps.

### RLS work

- Resident devices can read only their resident-safe data.
- Caregivers can access only residents covered by an active grant.
- Only privileged server functions can write decisions, notification results, and protected audit data.
- Revoked and expired grants immediately stop access.
- Raw clinical or staff-only fields are not directly readable by the resident client.
- Service-role credentials are never distributed in either app.

### Verification gate

- Migration applies cleanly to an empty Supabase project.
- Migration can be repeated through the normal migration workflow without manual edits.
- Automated tests cover every RLS policy with at least one allow and one deny case.
- Cross-resident reads and writes fail.
- Anonymous, expired, revoked, and wrong-role access fails.
- Audit and notification tables cannot be forged by resident clients.

## Milestone 3: Build the Server-Owned Answer Service

**Status: In progress as of October 31, 2026.** The initial server-owned slice now includes all four Edge Function entry points, shared authenticated resident-device resolution, deterministic question classification and answer checks, resident-safe response contracts, decision/check persistence, and idempotent help-request creation. Fictional local seed data provisions Maggie's development-only device identity against the existing breakfast, lunch, and Beth records. Pure decision tests cover confirmed, missing, draft, revoked, expired, conflicting, clinical, unsupported, timezone rollover, and repeated-query behavior. Authenticated local contract checks pass for the snapshot, confirmed lunch answer and decision trace, draft and clinical refusal, idempotent help creation, and status retrieval. Database-outage and partial-failure integration tests remain before this milestone is complete.

### Edge Functions

Implement versioned functions for:

- `get-resident-snapshot`
- `ask-resident-question`
- `create-help-request`
- `get-help-request-status`

The answer function must:

- Authenticate the caller and resolve the permitted resident.
- Classify supported question categories without making clinical interpretations.
- Retrieve candidate records using the resident's timezone.
- Check confirmation, visibility, revocation, expiration, conflicts, and freshness.
- Produce a deterministic resident-safe answer or an explicit cannot-confirm result.
- Persist the internal decision, matched records, rule checks, and timestamps.
- Avoid returning internal reasoning to the resident app.
- Offer help handoff when information cannot be safely confirmed.

### Decision cases

Tests must cover:

- One current confirmed event
- No matching event
- Draft or unconfirmed event
- Revoked event
- Expired event
- Multiple conflicting records
- Stale information
- Timezone and midnight rollover
- Repeated identical questions
- Unsupported and clinical questions
- Database outage or partial failure

### Verification gate

- Contract tests run against a local or dedicated test Supabase project.
- Every answer includes a decision ID for backend traceability without exposing internal details.
- Repeating a question never mutates source event data.
- Clinical questions never return inferred medical advice.
- Logs contain enough information for authorized staff to reconstruct a decision.

## Milestone 4: Connect and Harden the Resident App

**Status: Code complete; device verification in progress as of November 7, 2026.** The resident app has a URLSession-backed `SupabaseCompanionService`, protected Keychain sessions, all four resident-safe Edge Function contracts, protected snapshot caching, truthful stale timestamps, foreground refresh, cancellable resident operations, idempotent help requests, and automatic help-status polling. Loading, empty, offline, timeout, authentication, server, malformed-response, and cached-data states now have distinct resident-safe presentation and retry behavior. Transient session-refresh failures preserve the refresh token, backgrounding stops active work, and answer playback has a visible stop control. Automatic listening is limited to the foreground resident screen, with a tap-to-talk and typed fallback. The remaining Milestone 4 gate is physical-device verification of network loss, auth expiry, microphone interruption, and background/foreground restoration; no additional Milestone 4 feature code is currently planned.

### Supabase client

- Implement `SupabaseCompanionService` behind `CompanionService`.
- Authenticate and refresh the device session.
- Fetch the resident snapshot and Today events.
- Submit recognized or typed questions to the answer Edge Function.
- Create help requests with an idempotency key.
- Poll or subscribe for help-request status while the waiting view is open.
- Refresh after returning to the foreground.
- Cancel obsolete tasks when the resident starts a new flow or leaves a view.

### Offline and freshness behavior

- Cache the last successful resident-safe snapshot.
- Show a visible “updated” timestamp when cached data is presented.
- Distinguish loading, empty, offline, stale, timed-out, and server-error states.
- Never relabel cached or local data as current.
- Prevent duplicate question and help-request submissions while a request is in flight.
- Preserve the exact confirmed answer for “Read again.”

### Resident UX completion

- Retain screen 1 as the opening view.
- Retain screen 2 while recognized text is arriving.
- Keep confirmed-answer presentation limited to what Maggie sees.
- Retain the screen 4 Today timeline.
- Add a visible stop-reading control.
- Add current time if required by the final screen specification.
- Resolve and document whether listening starts automatically or requires a resident tap. Automatic listening requires explicit privacy approval because the original package called for short user-initiated sessions.

### Verification gate

- Local mode continues to work without a network.
- Supabase mode handles denied speech permission, auth expiry, network loss, timeout, stale cache, and server errors without crashing.
- Repeated taps create no duplicate questions or help requests.
- Backgrounding stops capture and safely restores the correct state on return.
- Resident screens display no staff-only reason, audit detail, database identifier, or recipient information that is not authorized.

## Milestone 5: Complete the Caregiver Workflow

### Event management

- Add authenticated caregiver navigation and resident selection based on active grants.
- Create, edit, correct, cancel, expire, and revoke events.
- Save new or materially edited events as drafts by default.
- Show a deliberate confirmation preview before publishing resident-visible information.
- Preserve correction and revocation history instead of overwriting audit evidence.
- Use optimistic concurrency to detect competing edits.
- Support timezone-aware schedules and completed-event state.
- Add authorized photo upload only after storage policies and consent checks are in place.

### Staff visibility

- Add decision history with staff-only reasons and matched records.
- Add an unresolved-question queue.
- Add audit filtering by resident, actor, action, and date.
- Make conflicting and stale data visible to caregivers before confirmation.

### Verification gate

- A caregiver can access only assigned residents.
- A draft never appears as a confirmed resident answer.
- Corrections change future answers while preserving the prior audit trail.
- Competing edits generate a conflict instead of silently overwriting data.
- Revocation immediately affects resident answers and Today.

## Milestone 6: Production Help Handoff and Notifications

### Request lifecycle

Use explicit request states such as:

- Created
- Routing
- Sent
- Acknowledged
- Responding
- Transferred
- Closed
- Failed

Notification provider state must remain separate, for example:

- Pending
- Provider accepted
- Delivered when available
- Failed
- Retrying

### Implementation

- Resolve recipients on the server from authorization, assignment, and availability.
- Add priority and sanitized context fields.
- Create one request per idempotency key.
- Send notifications from trusted server infrastructure using APNs.
- Record every attempt and provider response.
- Add retry and staffed fallback behavior.
- Let caregivers acknowledge, respond, transfer, and close a request.
- Show Maggie only truthful status supported by backend state.
- Never equate “notification accepted by provider” with “caregiver saw it.”

### Verification gate

- Duplicate client retries produce one logical request.
- No eligible recipient produces an honest failure/fallback state.
- Push-provider failure is recorded and retried according to policy.
- Acknowledgement changes resident-visible status independently of delivery.
- Transfer preserves request history and does not reset the request.
- Unauthorized users cannot view or change a request.

## Milestone 7: Accessibility, Reliability, and Pilot Readiness

### Accessibility

- Audit every resident view with Dynamic Type through accessibility sizes.
- Validate VoiceOver order, labels, traits, and state announcements.
- Verify sufficient color contrast.
- Respect Reduce Motion.
- Ensure critical actions remain usable without speech.
- Test speech recognition and synthesis on physical devices.

### Automated validation

- Keep decision rules covered by Swift Testing unit tests.
- Add service contract and decoding tests.
- Add database migration and RLS tests.
- Add Edge Function integration tests.
- Add XCUIAutomation flows for resident and caregiver critical paths.
- Diagnose and fix the current hosted simulator test-runner hang.

### Required failure-path tests

- Speech permission denied
- Microphone interruption
- No network and intermittent network
- Expired authentication
- Database unavailable
- Edge Function timeout
- Stale cache
- Repeated taps
- Notification provider unavailable
- No authorized recipient
- Conflicting event records
- Competing caregiver edits
- Revoked caregiver permission
- Lost or compromised resident device
- Timezone and day rollover

### Pilot gate

- Complete security and privacy review.
- Complete backup restore exercise.
- Complete a staging rehearsal of resident question through caregiver acknowledgement.
- Run on supported physical iPhones.
- Conduct a small supervised pilot with representative residents and caregivers.
- Record issues, owners, severity, and release-blocking status.

## Suggested Implementation Order

1. Freeze resident-safe contracts and make the service asynchronous.
2. Convert the schema into migrations and implement identity/RLS.
3. Build the snapshot and answer Edge Functions with backend tests.
4. Add `SupabaseCompanionService`, caching, and failure-state UI.
5. Complete caregiver event lifecycle and staff-only logs.
6. Implement help routing, APNs delivery, acknowledgement, and fallback.
7. Finish accessibility, UI automation, security review, and physical-device pilot.

This sequence intentionally establishes authorization and server-owned decisions before connecting production resident data.

## Definition of Done

The implementation is complete when:

- Maggie can ask by voice or typing and sees only a confirmed resident-safe response.
- Today shows only confirmed, completed, resident-visible events with honest freshness.
- Unknown, stale, conflicting, clinical, and unavailable answers are handled explicitly.
- A help request is idempotent, routed only to authorized recipients, and reports truthful status through acknowledgement or failure.
- Caregivers can manage the full event and request lifecycle with preserved audit history.
- Supabase authentication and RLS prevent cross-resident and cross-role access.
- Internal reasoning is available to authorized staff but absent from resident API payloads and views.
- Offline, timeout, duplicate, revocation, conflict, and notification failure paths are tested.
- Accessibility checks and critical XCUIAutomation flows pass.
- The complete workflow succeeds in staging and on a physical iPhone.

## Out of Scope for This Package

- Ambient or continuous background listening
- Live location or ETA maps
- Sensor integrations
- Automated medical interpretation or clinical advice
- Jazz controls
- Nonessential external photo enrichment

These may be reconsidered only after the core safety, authorization, handoff, and resident experience are operating reliably.
