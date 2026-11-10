# Package 2 — Caregiver, trusted data, and human handoff

## Outcome and boundary

Build the service and caregiver workflow that make the resident app's words
trustworthy. Caregivers confirm schedule facts; the service returns only
supported answers; unanswered questions reach people. This package owns the
data contract, authorization, decision rules, notifications, and audit trail.
Package 1 owns the native resident interface.

The current repository is a fictional class prototype. Its migrations include
intentionally open access policies, and its question logic contains hardcoded
demo names. Treat existing TypeScript and SQL as starting specifications, not
as production-ready code. Do not put real resident data into the current demo.

## Shared contract to publish first

Document and version the responses consumed by Package 1:

| Object | Minimum fields |
| --- | --- |
| `ResidentSnapshot` | resident ID, local date/time, display name, confirmed resident-visible timeline, available prompts, data-as-of time |
| `AnswerDecision` | decision (`confirmed` or `needs_human`), exact resident-facing text, fact ID, confirmation source/time, reason code for staff only |
| `HelpRequestStatus` | request ID, lifecycle status, authorized recipients, created/sent/acknowledged times, failure reason for staff only |

An API or Edge Function layer should expose resident-scoped operations such as
get snapshot, ask question, create help request, and get help-request status.
The resident client must not decide whether a fact is confirmed or contact
recipients directly. Include a request/idempotency key on mutations.

## Step 1 — Audit and normalize the existing prototype

1. Inventory [`0001_init.sql`](0001_init.sql), the later timeline migrations,
   [`types.ts`](types.ts), [`intents.ts`](intents.ts), and
   [`contextEngine.ts`](contextEngine.ts). Identify duplicate event models and
   choose one canonical source of truth for visits, meals, calls, and activities.
2. Remove names and times embedded in answer templates. Current demo data and
   logic refer to Anna, while the current screen narrative uses Beth.
3. Specify each fact's resident ID, event type, start/end time, timezone,
   resident-facing summary, confirmation status, confirmer, confirmation time,
   validity window, and visibility. Define how corrections revoke an old fact.
4. Specify request and notification states separately: a help request can
   exist even if a message failed, and sending a push is not the same as a
   person acknowledging it.
5. Create a fictional seed set matching the first acceptance scenario: Maggie,
   Erica, Beth, confirmed lunch at 12:00, and a visit with/without confirmation.

**Exit check:** Both packages can use the same fixtures and field definitions;
no resident-facing answer requires a hardcoded person or demo date.

## Step 2 — Establish the real-data security gate

1. Choose an identity model for staff, family, and the resident device. A
   shared resident tablet should be provisioned by staff and restricted to one
   resident; it should not expose caregiver controls.
2. Replace the prototype `using (true)` / `with check (true)` database policies
   in new migrations with least-privilege grants and row-level policies. Scope
   every read/write to the authorized resident and role. Keep privileged keys
   on the server only.
3. Test allow **and deny** cases for every table and operation: another
   resident's records, a family member without permission, an unauthenticated
   client, and a resident device attempting caregiver edits.
4. Define consent and retention rules for family contact, photos, voice input,
   and future location sharing. Document how permissions can be withdrawn.
5. Audit logging, backups, encryption settings, and a response process for
   compromised devices/accounts before any real-data pilot.

**Exit check:** Automated authorization tests prove that users cannot read or
alter records outside their role and resident scope. Until then, use fictional
data only.

## Step 3 — Build the caregiver confirmation workflow

1. Provide a small caregiver interface to create/edit meals, activities,
   visits, calls, and current staff status. Reuse the existing dashboard where
   practical rather than requiring a second native app for the first release.
2. Make “draft/unconfirmed” the default. Require a deliberate confirmation
   action and record who confirmed it and when. Show the resident-facing copy
   before the caregiver publishes it.
3. Support correction, cancellation, and expiration. A changed visit time
   must replace or revoke the prior answer immediately.
4. Make “Today so far” a view of confirmed completed events; do not equate a
   scheduled event with something that happened. Photos require an authorized
   source and explicit association with the event.
5. Log changes and expose a simple staff view of recent confirmations and
   unresolved questions.

**Exit check:** Erica can confirm lunch at 12:00, correct it, and see the
resident answer change accordingly; an unconfirmed lunch never appears as a
completed event.

## Step 4 — Implement the answer-decision service

1. Adapt the deterministic classification/answer rules in [`intents.ts`](intents.ts)
   to the canonical fact model. Keep all resident-facing claims sourced from
   confirmed, current facts or approved fixed wording.
2. Define explicit results for exact match, missing fact, unconfirmed fact,
   conflicting facts, stale fact, and service outage. Missing/conflicting/stale
   results return `needs_human`, not a guessed answer.
3. Keep clinical questions out of automated answers. Define a separate,
   staffed response policy for symptoms, medication, falls, and emergencies;
   the resident app must not imply it replaces an emergency call system.
4. Record a staff-only reason code, matched fact IDs, and decision timestamp
   for audit. Do not send internal decision trace or “thought process” to the
   resident app.
5. Unit-test the lunch, Beth-visit, repeated-question, conflicting-update,
   and no-confirmed-answer scenarios. Test timezone/day rollover.

**Exit check:** “When is lunch?” returns the confirmed time and source; “When
is Beth coming?” with no confirmed visit returns a handoff decision.

## Step 5 — Build an accountable human-handoff path

1. Create a help request with resident ID, question/context summary, priority,
   idempotency key, status, and timestamps. Restrict its content to what the
   recipient needs.
2. Resolve recipients from configured care-team and family permissions. Erica
   may receive a staff request; Beth receives a family update only when
   authorized for that type of request. Do not hardcode routing by name.
3. Send notifications from the server. Record provider acceptance, delivery
   evidence if available, recipient acknowledgement, and failure separately.
   Push delivery is not guaranteed, so build a staffed queue and a fallback
   when no one acknowledges within the agreed window.
4. Let staff acknowledge, respond, transfer, and close a request. Let the
   resident client read a simplified status without seeing private staff notes.
5. Prevent duplicate requests from rapid taps or retries. Audit recipient,
   status transitions, and the exact wording shown to the resident.

**Exit check:** One unanswered question creates one request; authorized people
are contacted; the resident sees “sent” before acknowledgement and a different
state after a person responds. A failed push remains visible in the staff queue.

## Step 6 — Integrate and validate the full loop

1. Connect Package 1 to the test/staging API. Keep fictional fixtures for
   previews and deterministic tests.
2. Run the happy path: Erica confirms lunch at 12:00; Maggie asks; the app
   displays and speaks the sourced answer; the decision log records the fact.
3. Run the no-answer path: remove confirmation for Beth's visit; Maggie asks;
   the service returns `needs_human`; a request reaches Erica and, if permitted,
   Beth; an acknowledgement updates Maggie's waiting view.
4. Run failure paths: database unavailable, stale cache, push unavailable,
   recipient not configured, duplicate tap, competing edits, revoked family
   permission, and device loss.
5. Pilot with caregivers and representative users using a written observation
   script. Resolve confusion and failure cases before broadening scope.

**Package complete when:** both paths run end to end with auditable sources,
tested authorization, and an observable fallback for notification failure.

## Work deliberately deferred

- Beth's live map and ETA: require her opt-in, revocation, location freshness,
  and a safe behavior when sharing stops. Never derive an ETA from a mere visit
  plan.
- Continuous listening and sensors: the current README says the prototype has
  no background audio or sensors; the slide's sensor-check illustration is not
  an implemented data source.
- Automated medical interpretation, emergency triage, and fabricated status
  estimates: outside this package's first release.

## References

- [Supabase row-level security](https://supabase.com/docs/guides/database/postgres/row-level-security)
- [Apple notification delivery behavior](https://developer.apple.com/documentation/usernotifications)
- [Package 1 — Resident-facing iOS app](ios-resident-app-package.md)
