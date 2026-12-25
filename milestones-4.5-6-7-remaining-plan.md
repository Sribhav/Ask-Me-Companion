# Remaining work for Milestones 4.5, 6, and 7

## Summary

- **Milestone 4.5:** Functionally complete, but reopen it for credential and production-build hardening.
- **Milestone 6:** Core handoff, notification delivery code, retries, fallback, and true transfer are implemented. The resident-on-iPhone/caregiver-on-simulator happy path is verified. External Cron/APNs setup and the remaining production verification gates are still open, so the milestone is not yet complete.
- **Milestone 7:** Unit/RLS coverage and some physical-device verification exist. Formal accessibility audits, UI/integration automation, failure testing, security review, backup rehearsal, and the supervised pilot remain.

## Milestone 4.5 — Identity and access hardening

1. Remove Maggie and Erica passwords from the shared Xcode scheme and committed migration files.
2. Rotate both exposed development passwords and invalidate existing sessions.
3. Replace direct `auth.users` migration provisioning with a repeatable development-only Admin API script that reads credentials from environment variables.
4. Keep an example secrets file with placeholders; store real values in an untracked per-user configuration.
5. Add a build/configuration test ensuring Release builds contain no device email, password, service-role key, or development provisioning values.
6. Verify the complete hosted flow again:
   - New account initially has no access.
   - Invitation acceptance grants only the requested resident capabilities.
   - Recovery and token refresh do not broaden access.
   - Suspension, revocation, expiration, and account deactivation immediately remove access.
   - Cross-resident Data API and Edge Function calls fail.
7. Rerun the full linked RLS suite after credential remediation and record the results.

## Milestone 6 — Production help handoff

### Current status (November 25, 2026)

- Complete in the app and hosted Supabase: durable caregiver inbox, live updates, availability-aware routing, bounded retries, staffed fallback, transfer-to-queue history, caregiver actions, audit history, notification endpoint registration, APNs provider code, and staff-only delivery-attempt status.
- Complete in the app and hosted Supabase: transfer to a specific eligible caregiver, including preserved assignment history and a named audit entry.
- Verified: Xcode build succeeds, 46 iOS tests pass, and 90 hosted database/RLS tests pass.
- Verified manually: with the resident app running on a physical iPhone and the caregiver app running in the simulator, the cross-device handoff behavior and resident-visible status changes work as expected.
- External setup still required: activate the one-minute retry Cron job using `supabase/RETRY_CRON_SETUP.md`; add Apple Push Notifications capability and APNs credentials after joining the paid Apple Developer Program.
- Remaining gates: verify provider failure/retry and fallback behavior, transfer-history preservation, and unauthorized access in the hosted environment; then run Maggie-to-Erica end-to-end testing with APNs enabled on physical devices.
- **Completion assessment:** the cross-device happy path is complete, but Milestone 6 remains open until the remaining verification gates pass.

### Delivery infrastructure

1. Add an authorized notification-endpoint table for caregiver APNs device tokens, including environment, enabled state, last-seen time, and revocation.
2. Register and refresh APNs tokens from the caregiver app; revoke them on sign-out, account deactivation, or reported device loss.
3. Add a trusted APNs provider implementation. Keep the current webhook adapter for development/testing.
4. Continue treating the caregiver inbox as successful in-app routing, while tracking APNs acceptance separately in `notification_attempts`.
5. Never label APNs acceptance as caregiver acknowledgement or confirmed delivery.

### Routing, retries, and transfer

1. Resolve recipients using active resident access, `manage_help_requests`, enabled notification endpoints, and availability.
2. Send only sanitized context: resident display name, request ID, question summary, priority, and request timestamp.
3. Add a scheduled retry worker with bounded exponential backoff and a maximum attempt count.
4. Add an explicit staffed fallback queue for no recipient, exhausted retries, and provider outages.
5. Replace the current “Transfer to care team” behavior—which incorrectly returns the request to `sent`—with a transfer RPC that:
   - Selects a target caregiver or staffed queue.
   - Marks prior assignments transferred.
   - Creates the new assignment.
   - Preserves request and notification history.
   - Writes an audit entry.
6. Complete caregiver UI for acknowledge, written response, transfer target, close, and staff-only delivery-attempt status.
7. Preserve the resident-safe status wording for sent, acknowledged, transferred, closed, and genuinely failed requests.

### Verification

- **Passed manually:** resident on physical iPhone to caregiver on simulator, including the expected handoff and resident-visible status behavior.
- Test and record idempotent retries, no eligible recipient, APNs rejection, retry exhaustion, acknowledgement independently of provider delivery, response, transfer-history preservation, and unauthorized access.
- Add Edge Function integration tests for request creation/status and database RPC tests for every caregiver transition.
- After APNs is enabled, run an end-to-end physical-device test from Maggie’s **Ask Erica** button through Erica’s acknowledgement and resident-visible status update. The current iPhone-to-simulator test does not satisfy this APNs production gate.

## Milestone 7 — Accessibility and pilot readiness

### Event lifecycle consistency fixes

1. Route resident overview wording such as “What’s for today?” directly to Today so an overview response cannot appear without the timeline. **Implemented December 12, 2026.**
2. Replace display-only shift assignments with shifts backed by provisioned caregiver identities; until Alex has an account and resident grant, hosted development shifts must reference Erica only. **Implemented and deployed December 12, 2026; hosted schema lint passes.**
3. Model scheduled time separately from completion time. Confirmation publishes a resident-visible planned event; completion records `completed_at` without overwriting the scheduled time. **Implemented and deployed December 12, 2026.**
4. Generate lifecycle-aware resident wording: draft/unconfirmed before caregiver confirmation, “planned at …” after confirmation, and “you did … at …” after completion. **Implemented and deployed December 12, 2026 for meals, calls, visits, activities, appointments, sleep, daily care, wake observations, and medication-safe responses.**
5. Include confirmed planned events and confirmed completed events in Today with distinct status treatment, while continuing to exclude drafts, revoked records, and unauthorized data. **Implemented and deployed December 12, 2026.**
6. Define delayed completion behavior: if a noon event is marked complete at 6 PM, preserve noon as the scheduled time and record 6 PM as the documentation time unless the caregiver supplies an explicit actual occurrence time. Never claim the event happened at 6 PM merely because that is when it was marked complete. **Implemented December 12, 2026, including caregiver actual-occurrence-time input.**

### Accessibility

1. Audit every resident screen at all accessibility Dynamic Type sizes and repair clipping, overlap, and fixed-height layouts. **Source audit and AX5 layout repairs implemented December 12, 2026; automated largest-text resident timeline coverage added.**
2. Audit VoiceOver order, labels, traits, focus changes, and announcements for listening, resolving, answers, Today, and support status. **Implemented December 12, 2026; resident UI tests now assert combined accessible timeline rows.**
3. Measure WCAG contrast for all resident and caregiver states, including disabled controls and error/support screens. **Branded resident foreground/background pairs measured and repaired to exceed 4.5:1 on December 12, 2026; system semantic disabled and error colors remain adaptive.**
4. Respect Reduce Motion and avoid animation-dependent status communication. **Implemented globally December 12, 2026; state changes remain communicated through text, symbols, and accessibility labels.**
5. Verify every critical path works through touch/typing without speech. **Implemented December 12, 2026: typing is always available independently of speech state, quick choices and Today remain touch-accessible, and XCUI coverage exercises a typed confirmed question.**
6. Test speech recognition, interruptions, and synthesis on supported physical iPhones.

### Automated reliability

1. Add service contract/decoding fixtures for every Auth, Edge Function, PostgREST, and RPC response, including legacy backend values. **Core boundary fixtures implemented December 12, 2026 for Auth sign-in/refresh, resident snapshot/answer/help lifecycle Edge Functions, PostgREST legacy provider state, and scalar RPC decoding, including malformed-response rejection.**
2. Add Edge Function integration tests beyond the current pure decision-rule tests. **Implemented December 12, 2026 for HTTP request/response contracts and resident grant/device authorization using real Fetch API requests and chained database test doubles.**
3. Create an XCUIAutomation target covering:
   - Resident confirmed answer. **Implemented and passing December 13, 2026.**
   - Unanswered question and Ask Erica. **Implemented and passing December 13, 2026.**
   - Today timeline. **Implemented and passing December 13, 2026.**
   - Caregiver login and request acknowledgement. **Implemented December 13, 2026; acknowledgement now exercises the seeded request through its acknowledged UI state.**
   - Draft, preview, and confirmation. **Preview and confirmation implemented and passing December 13, 2026.**
   - Access denial/revocation.
   - Caregiver navigation to the Shift coverage tab. **Implemented and passing December 13, 2026.**
4. Diagnose and eliminate the hosted simulator test-runner hang. **Resolved December 13, 2026 by disabling automatic speech capture during UI tests, isolating stored authentication state, terminating launched apps in teardown, and bounding individual test execution; the complete 95-test plan passes.**
5. Automate the required failure matrix: permissions, microphone interruption, offline/intermittent network, expired auth, database/function failure, timeout, stale cache, repeated taps, provider outage, no recipient, conflicts, competing edits, revoked access, lost device, and timezone rollover. **Automated coverage implemented through December 13, 2026 for speech and microphone permission denial with typed/quick-choice fallback, background/microphone interruption, offline and intermittent-network recovery, timeout faults, expired authentication refresh, database/function failure, stale cache, repeated help taps, provider outage retry, no-recipient fallback, revision conflicts/competing edits, revoked facts/access, lost-device authorization, and timezone rollover.**

### Pilot gate

1. Complete and document the security/privacy review, retention policy, compromised-device response, and production-secret review.
2. Perform and document a Supabase backup restoration exercise.
3. Rehearse the complete workflow in staging.
4. Run on the supported physical iPhone models.
5. Conduct a small supervised pilot with representative residents, caregivers, and authorized family participants.
6. Track every pilot issue with owner, severity, resolution, and release-blocking status.
7. Require all accessibility, security, handoff, and deterministic-answer gates to pass before Milestone 8 begins.

## Assumptions

- APNs remains required because Milestone 6 explicitly defines production push delivery.
- The in-app caregiver inbox remains the primary durable handoff and APNs is an additional alert channel.
- The product remains deterministic through Milestone 7; model-specific grounding and prompt-injection gates belong to Milestone 8.
- Existing deployed migrations remain recorded, but future development-account provisioning will no longer contain plaintext credentials.
