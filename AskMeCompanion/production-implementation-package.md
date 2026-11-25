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

## Milestone 4.5: Establish User Accounts, Identity, and Access

**Status: Complete as of November 19, 2026.** Supabase Auth registration, sign-in, session refresh, password recovery, invitation acceptance, resident-device provisioning, resident-scoped access administration, and self-service account deactivation are implemented. Invitation secrets are stored only as hashes and shown once for manual secure sharing. Creating an account grants no resident access. Administrators can issue role-constrained invitations and suspend, resume, or revoke grants, with each lifecycle change audited. The linked development database passes 74 allow-and-deny policy assertions.

This milestone must be completed before the caregiver workflow in Milestone 5. Authentication alone is not authorization: resident, caregiver, and family access must be derived from explicit resident relationships and active grants rather than a client-selected or global role.

### Account and invitation flows

- Add Supabase Auth registration and sign-in for caregivers and family members.
- Add caregiver- or administrator-assisted resident account and resident-device provisioning.
- Define account recovery, invitation acceptance, sign-out, session refresh, and account deactivation behavior.
- Keep development device credentials out of production builds and source control.
- Do not grant resident access merely because a person created an account.

### Roles, relationships, and capabilities

- Link each authenticated identity to a profile.
- Represent resident, caregiver, family, and administrator relationships as resident-scoped grants.
- Support different capabilities per resident, including viewing timelines, preparing drafts, confirming information, managing help requests, and administering access.
- Allow one person to hold different relationships or capabilities for different residents.
- Record grant creation, acceptance, expiration, suspension, and revocation in the audit trail.
- Keep resident-device authorization distinct from human user authorization.

### Verification gate

- A new account has no resident access until an authorized invitation or provisioning flow grants it.
- Residents, caregivers, family members, administrators, and resident devices pass explicit allow-and-deny RLS tests.
- Family capabilities can be narrower than caregiver capabilities.
- Revoked, expired, suspended, unrelated, and wrong-role identities immediately lose access.
- Account recovery and token refresh do not broaden the user’s resident grants.
- Cross-resident access fails through both the Data API and Edge Functions.

## Milestone 5: Complete the Caregiver and Family Workflow

**Status: Complete and deployed to the linked development project as of November 19, 2026.** The caregiver and family flows use active resident-scoped grants and capabilities, preserve draft and correction history, enforce confirmation and optimistic concurrency, expose completed-event state, and keep family views resident-safe. Authorized event-photo upload is protected by active photo consent, a private size-limited bucket, server-side capability checks, expiring media authorization, and audit history. The verification suite covers the resident, caregiver, family, administrator, revoked, expired, and unrelated access boundaries.

### Event management

- Add authenticated caregiver and family navigation with resident selection based on active grants.
- Render actions from server-authorized capabilities rather than client-side role labels.
- Create, edit, correct, cancel, expire, and revoke events only when the caller has the required resident-scoped capability.
- Save new or materially edited events as drafts by default.
- Show a deliberate confirmation preview before publishing resident-visible information.
- Preserve correction and revocation history instead of overwriting audit evidence.
- Use optimistic concurrency to detect competing edits.
- Support timezone-aware schedules and completed-event state.
- Add authorized photo upload only after storage policies and consent checks are in place.

### Staff and family visibility

- Add decision history with staff-only reasons and matched records.
- Give family members only the resident-safe or explicitly authorized fields allowed by their grants.
- Keep clinical, staff-only, audit, and internal decision fields unavailable to family accounts unless a specific policy authorizes them.
- Add an unresolved-question queue.
- Add audit filtering by resident, actor, action, and date.
- Make conflicting and stale data visible to caregivers before confirmation.

### Verification gate

- A caregiver or family member can access only residents covered by active grants.
- Each user sees and performs only the operations authorized by their resident-scoped capabilities.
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
- Conduct a small supervised pilot with representative residents, caregivers, and authorized family participants.
- Record issues, owners, severity, and release-blocking status.

## Milestone 8: Grounded Natural-Language Questions and Responses

This milestone begins only after the Milestone 7 pilot gate is complete. Question examples and an offline evaluation set may be collected earlier, but production behavior must remain deterministic while the core safety, accessibility, authorization, and handoff workflows are being validated.

The model may interpret language and compose wording from verified facts. It must not become the source of truth, receive database credentials, generate unrestricted SQL, bypass RLS, or decide independently whether information is safe to show.

### Evaluation preparation

- Build a de-identified evaluation set of realistic resident questions and paraphrases before enabling an LLM in production.
- Include ambiguity, incomplete speech, repeated questions, unsupported requests, clinical questions, missing facts, stale facts, conflicts, revocations, and timezone rollover.
- Define measurable intent accuracy, groundedness, privacy, latency, escalation, and availability thresholds.
- Preserve the current deterministic classifier as a fallback and comparison baseline.

### Structured question understanding

- Have the model return a versioned, typed query plan rather than SQL.
- Limit plans to an allowlist of supported intents and validated parameters, such as completed events, meal status, schedule, visit, call, and current location.
- Reject unknown fields, invalid dates, unapproved intents, excessive ranges, and plans requiring clinical interpretation.
- Resolve relative dates such as “today” using the resident’s authorized timezone on the server.
- Treat model output as untrusted input and validate it before any data access.

### Authorized query execution

- Map each accepted query plan to a parameterized, server-owned database function or repository method.
- Apply the caller’s identity, resident-scoped grants, device registration, and RLS to every operation.
- Continue deterministic checks for confirmation, visibility, completion, freshness, revocation, expiration, and conflicts.
- Distinguish evidence such as “breakfast was served” from stronger claims such as “the resident ate breakfast.”
- Return only a resident-safe verified-facts envelope to the response composer.
- Do not expose table names, arbitrary joins, staff-only columns, raw audit data, or unrestricted text-to-SQL capability to the model.

### Grounded response composition

- Initially keep controlled response templates while evaluating model-based question understanding independently.
- Add model-written resident wording only after structured intent performance meets the evaluation thresholds.
- Constrain response composition to the verified-facts envelope and approved safety instructions.
- Preserve confirmation provenance, freshness, honest uncertainty, and the existing human-handoff path.
- Fall back to deterministic templates when the model is unavailable, slow, produces invalid output, or fails a safety check.
- Store model version, prompt version, query-plan version, verified source references, and response outcome in staff-only audit records without exposing hidden reasoning to residents.

### Verification gate

- The model cannot execute or return arbitrary SQL.
- Cross-resident, cross-role, prompt-injection, and data-exfiltration tests fail closed.
- Generated answers contain no factual claim unsupported by the verified-facts envelope.
- Draft, hidden, revoked, expired, conflicting, and clinical information never becomes a confident answer.
- Model unavailability leaves the deterministic resident flow and human handoff operational.
- Latency and accessibility remain acceptable on supported physical devices.
- Offline and supervised evaluations meet the approved accuracy, groundedness, privacy, and escalation thresholds before rollout.

## Suggested Implementation Order

1. Freeze resident-safe contracts and make the service asynchronous.
2. Convert the schema into migrations and implement the initial device identity/RLS model.
3. Build the snapshot and answer Edge Functions with backend tests.
4. Add `SupabaseCompanionService`, caching, and failure-state UI.
5. Complete Milestone 4.5 user accounts, invitations, resident relationships, capabilities, and authorization tests.
6. Complete the caregiver and family event lifecycle and staff-only logs.
7. Implement help routing, APNs delivery, acknowledgement, and fallback.
8. Finish accessibility, UI automation, security review, and the physical-device pilot.
9. After the pilot gate, introduce evaluated LLM question understanding and grounded response composition through typed query plans and server-owned query functions.

This sequence establishes identity and authorization before multi-user workflows, validates the deterministic product through a supervised pilot, and introduces nondeterministic model behavior only after the safety and reliability baseline is operating.

## Definition of Done

The implementation is complete when:

- Maggie can ask by voice or typing and sees only a confirmed resident-safe response.
- Today shows only confirmed, completed, resident-visible events with honest freshness.
- Unknown, stale, conflicting, clinical, and unavailable answers are handled explicitly.
- A help request is idempotent, routed only to authorized recipients, and reports truthful status through acknowledgement or failure.
- Caregivers can manage the full event and request lifecycle with preserved audit history.
- Authorized family members can use only the resident data and actions granted to their relationship.
- Account creation alone grants no resident access.
- Supabase authentication, resident-scoped grants, capabilities, and RLS prevent cross-resident and cross-role access.
- Internal reasoning is available to authorized staff but absent from resident API payloads and views.
- Offline, timeout, duplicate, revocation, conflict, and notification failure paths are tested.
- Accessibility checks and critical XCUIAutomation flows pass.
- The complete deterministic workflow succeeds in staging and on a physical iPhone.
- After Milestone 8 is enabled, every model-written factual claim is grounded in a server-verified facts envelope and the deterministic fallback remains available.

Milestones 1 through 7 define production and pilot readiness for the deterministic product. Milestone 8 is a post-pilot enhancement and is not required to validate the original resident, caregiver, family, and handoff workflows.

## Out of Scope for This Package

- Ambient or continuous background listening
- Live location or ETA maps
- Sensor integrations
- Automated medical interpretation or clinical advice
- Unrestricted LLM-generated SQL or direct model access to the database
- Model-generated answers that are not grounded in server-verified resident-safe facts
- Jazz controls
- Nonessential external photo enrichment

These may be reconsidered only after the core safety, authorization, handoff, and resident experience are operating reliably.
