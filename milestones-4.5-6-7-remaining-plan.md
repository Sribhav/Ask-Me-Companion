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

### Accessibility

1. Audit every resident screen at all accessibility Dynamic Type sizes and repair clipping, overlap, and fixed-height layouts.
2. Audit VoiceOver order, labels, traits, focus changes, and announcements for listening, resolving, answers, Today, and support status.
3. Measure WCAG contrast for all resident and caregiver states, including disabled controls and error/support screens.
4. Respect Reduce Motion and avoid animation-dependent status communication.
5. Verify every critical path works through touch/typing without speech.
6. Test speech recognition, interruptions, and synthesis on supported physical iPhones.

### Automated reliability

1. Add service contract/decoding fixtures for every Auth, Edge Function, PostgREST, and RPC response, including legacy backend values.
2. Add Edge Function integration tests beyond the current pure decision-rule tests.
3. Create an XCUIAutomation target covering:
   - Resident confirmed answer.
   - Unanswered question and Ask Erica.
   - Today timeline.
   - Caregiver login and request acknowledgement.
   - Draft, preview, and confirmation.
   - Access denial/revocation.
4. Diagnose and eliminate the hosted simulator test-runner hang.
5. Automate the required failure matrix: permissions, microphone interruption, offline/intermittent network, expired auth, database/function failure, timeout, stale cache, repeated taps, provider outage, no recipient, conflicts, competing edits, revoked access, lost device, and timezone rollover.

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
