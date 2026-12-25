# Combined In-App-First Milestone 7 and Twenty-Question Suite Plan

## Summary

Complete Milestone 7 around the durable caregiver inbox while deferring paid APNs signing and physical-device push certification. Preserve the existing APNs implementation behind an explicit feature gate.

Expand the deterministic answer service to approximately 20 resident question families. Answers must distinguish confirmed facts, future plans, historical routines, missing evidence, conflicts, and unauthorized information. Missing, uncertain, or urgent cases use the existing idempotent caregiver handoff.

A supervised, non-emergency inbox pilot may proceed if a named caregiver actively monitors requests. Unattended use, push guarantees, and Milestone 8 remain blocked on APNs certification.

## Delivery and Milestone Changes

### In-app-first notification mode

- Add a typed notification-delivery configuration:
  - `inAppOnly`: default in every environment.
  - `apns`: explicit opt-in after paid signing and backend credentials are available.
- In `inAppOnly` mode:
  - Do not request notification permission or register for remote notifications.
  - Hide caregiver push-registration controls and APNs status.
  - Do not register or revoke device-token endpoints.
  - Continue Supabase Realtime inbox updates and foreground refresh.
- Preserve the APNs registration, endpoint, provider, and database code for later activation.
- Allow inbox routing without an APNs endpoint. Eligibility continues to require active resident access, `manage_help_requests`, and caregiver availability.
- Keep these states distinct:
  - Request persisted and routed to inbox.
  - External provider accepted an alert.
  - Caregiver acknowledged the request.
  - Caregiver responded or closed the request.

### Non-APNs Milestone 6 completion

- Activate and verify the one-minute retry Cron in development or staging.
- Test unauthorized access, no-recipient routing, fallback, provider simulation, bounded retries, retry exhaustion, idempotency, targeted transfers, and preserved history.
- Mark Milestone 6 as: **in-app workflow complete; APNs production certification deferred**.
- Record sanitized hosted verification evidence with date, environment, commands, assertion counts, and results.

### Standard escalation sequence

1. Tell the resident what is known and what is uncertain.
2. Create one idempotent help request when human confirmation is needed.
3. Display routing and acknowledgement honestly without implying the caregiver has seen it.
4. Present the caregiver’s response when received.
5. Route configured urgent health or medication concerns immediately instead of waiting for ordinary retry timing.

Historical patterns may provide context but never prove what happened today.

## Twenty-Question Service Matrix

| Question | Specific services required | Example response behavior |
|---|---|---|
| 1. **Did I have dinner?** | Confirmed meal records, dining schedule, menu, historical routine, help requests. | **Confirmed:** “Yes, you had dinner at 6:15 PM in the dining room. You had soup and a sandwich.” **Planned:** “Not yet. Dinner is planned for 6:00 PM.” **Unconfirmed:** “I can’t confirm that you had dinner yet. I can ask someone to check.” **No record:** Mention the normal routine only as context, then escalate. |
| 2. **Did I wake up late?** | Confirmed wake observation, resident timezone, configurable usual-time range, historical wake records. | **Not late:** “You woke up at 7:20 AM. That was close to your usual time.” **Late:** “You woke up at 9:10 AM, which was later than your usual time of 7:30 AM.” **Time only:** State the confirmed time without judging it. **Missing:** Explain that today is unconfirmed and escalate. |
| 3. **When did Beth call?** | Call records, contact directory, duration, planned calls, name disambiguation. | State confirmed time and optional duration. Distinguish a planned call from a completed call. If multiple people share the name, ask which person the resident means. |
| 4. **Did I take my medicine on time?** | Authorized medication administration record, scheduled time, provenance, urgent caregiver escalation. | State only what the medication record confirms. If missing, possibly late, or conflicting: “I can’t safely answer that. I’ll ask a caregiver to check your medication record.” |
| 5. **I am feeling tired. Why?** | Conversational intent detection, symptom-safety rules, urgent routing. No diagnosis. | “I’m sorry you’re feeling tired. I can’t tell what is causing it, but I can ask a caregiver to check on you.” Escalate immediately if paired with urgent symptoms. |
| 6. **I am thirsty / Can I have water?** | Request classification, confirmed nearby-item record, authorized hydration restrictions, caregiver assistance. | If confirmed: “There is water on the table beside you.” If help is wanted: “I’ll ask someone to bring you water.” If restrictions are unknown: ask a caregiver rather than recommending fluids. |
| 7. **Where is Margaret or Beth now?** | Person directory, relationship, timestamped observation, visit schedule, location-sharing consent, authorization. | “The latest update says Margaret was in the garden at 2:10 PM. She may have moved.” For visitors, describe the scheduled visit. Refuse unauthorized location disclosure and offer contact help. |
| 8. **What am I doing next?** | Resident-local clock, confirmed schedule, revisions/cancellations, location and preparation details. | “Your next activity is music at 2:00 PM in the activity room.” If nothing is confirmed, say so without inventing an activity. |
| 9. **Did I have breakfast or lunch?** | Parameterized verified meal service, completion time, menu, schedule, routine context. | Use the same confirmed/planned/unconfirmed/no-record branches as dinner, scoped to the requested meal. |
| 10. **Who visited me today?** | Confirmed visits, visitor directory, arrival/departure observations, consent and visibility. | List only confirmed visits. Keep scheduled-but-uncompleted visits separate. |
| 11. **When is my appointment?** | Appointment schedule, timezone, transport/preparation details, revisions and cancellation state. | State the confirmed appointment and relevant preparation. If cancelled, do not repeat the obsolete time as current. Escalate when no replacement is confirmed. |
| 12. **Did I shower or get dressed today?** | Authorized activities-of-daily-living record, source confirmation, privacy controls. | State only the minimally necessary confirmed fact. If missing, offer to ask a caregiver without exposing unnecessary personal details. |
| 13. **Did I go to the garden or activity?** | Completed activity/attendance record, schedule, time, location. | Distinguish confirmed attendance from a merely planned activity. |
| 14. **Did I sleep well last night?** | Authorized sleep observations or device data, care-team-defined criteria, usual pattern. | Report confirmed sleep times or interruptions. Do not claim sleep was “good” without an approved criterion. If evidence is insufficient, say so. |
| 15. **Where are my glasses or hearing aids?** | Timestamped item-placement record, optional consented caregiver photo, help request. | “Your glasses were placed on the bedside table at 8:40 AM.” Add freshness language because the item may have moved. Escalate if unknown. |
| 16. **Who is coming to see me today?** | Confirmed visit schedule, visitor identity, cancellations, resident-local day. | List confirmed scheduled visitors and times. If none exist, say there are no confirmed visits rather than promising nobody will come. |
| 17. **Where am I?** | Resident-device assignment, confirmed facility/room record, recent relocation event, freshness. | “You’re at Maple House, in your room.” Use timestamped wording for recent location observations. Do not infer location from the phone without explicit authorization. |
| 18. **What day or time is it?** | Trusted clock, resident timezone, locale. | “It’s Thursday, November 26. The time is 2:15 PM.” Report an error if trustworthy time is unavailable. |
| 19. **I feel dizzy / I have pain / I don’t feel well.** | Urgent-language classifier, escalation policy, immediate staff routing, organization-approved emergency action. | “I’m sorry you’re not feeling well. I’ll get someone to check on you now.” Never diagnose or provide unapproved treatment advice. |
| 20. **What is this?** *(image question)* | Explicit camera action, administrator-recorded resident consent, on-device Vision processing, no image retention, confidence threshold, human fallback. | A safe high-confidence object may be named. Uncertainty, medication, people, health-related images, or processing failures receive a human fallback. |

## Answer-Service Implementation

**Hosted parity status (December 2, 2026): Complete for the twenty-question suite.** The hosted decision service now recognizes hydration-help requests and next-event questions in addition to the previously deployed intents. Hydration always uses the caregiver safety fallback, while next-event resolution selects only the earliest future event that is current, confirmed, resident-visible, uncompleted, and backed by an active confirmation. The deployed development function was verified with Maggie's authenticated resident account and hosted three-week schedule.

### Intent and evidence model

- Add intents for meals, wake time, calls, medication timing, symptoms, hydration, person location, next event, visits, appointments, daily-care activities, sleep, personal items, current location, date/time, and consent-gated image identification.
- Extract structured entities including meal type, person, relationship, medication period, activity, appointment, item, symptom, and requested date.
- Represent evidence explicitly as:
  - `confirmed`
  - `planned`
  - `historicalPattern`
  - `unconfirmed`
  - `conflicting`
  - `unauthorized`
  - `missing`
- Keep internal evidence classifications, record identifiers, confidence, and decision checks out of resident DTOs.

### Data and authorization

- Reuse confirmed events for meals, calls, visits, appointments, activities, and scheduled information.
- Add server-owned records or projections for wake/sleep observations, daily-care completion, personal-item placement, and timestamped person observations.
- Every observation carries resident scope, source, timestamp, visibility, confirmation state, and validity/freshness.
- Store routine baselines separately from today’s events so “usual” behavior cannot become evidence of completion.
- Require medication questions to use an authorized medication-record source, never an ordinary schedule or note.
- Apply relationship, consent, and authorization checks before disclosing another person’s location.
- Require identity clarification when a name matches multiple people.
- Defer image processing to the future model/vision milestone; define its contract and safety cases now without enabling camera upload in the pilot.

### Safety behavior

- Never diagnose symptoms or infer why a resident feels unwell.
- Never describe scheduled medication as administered.
- Never describe planned events as completed.
- Never describe historical behavior as proof of today’s behavior.
- Add freshness language to people, rooms, and movable personal items.
- Use organization-approved urgent routing for medication uncertainty, dizziness, severe pain, breathing difficulty, falls, or other configured high-risk phrases.

## Milestone 7 Readiness Work

### Accessibility

**Resident source-audit status (December 2, 2026): Passed.** The resident start, listening, answer, Today, support, and failure paths now use semantic Dynamic Type styles with scrollable overflow; headers adapt from horizontal to vertical layouts; answer, support, and failure transitions move accessibility focus to the new primary content; meaningful controls have spoken labels or text labels; decorative symbols are hidden; and known foreground/background combinations meet the applicable WCAG contrast thresholds. Physical-device VoiceOver, Accessibility Inspector, Reduce Motion, and smallest-to-AX5 visual evidence remain part of the pilot gate.

- Audit resident and caregiver screens at all Dynamic Type sizes.
- Repair clipping, fixed-height failures, overlap, and inaccessible control layouts.
- Audit VoiceOver labels, traits, reading order, focus changes, and announcements.
- Measure contrast in normal, disabled, error, listening, answer, and support states.
- Respect Reduce Motion and ensure status is never communicated by animation alone.
- Verify all essential paths work through touch and typing without speech.

### Reliability and automation

**Service-contract fixture status (December 5, 2026): Complete.** Deterministic URL-level fixtures now exercise the production Supabase client across Auth token decoding, Edge Function answers, PostgREST records, scalar RPC responses, legacy provider status and non-fractional timestamps, expired-session refresh, and malformed response rejection. These fixtures are included in the current 84-test Xcode suite.

**Deterministic fault-injection status (December 5, 2026): Complete for the automated client matrix.** URL-level faults now verify offline snapshot fallback with explicit stale-cache marking, request timeout propagation, safe database/service outage errors, expired-session refresh, and malformed payload rejection. App-level tests verify repeated help taps create one request and background interruption cancels an in-flight question. Existing deterministic suites cover speech resumption, stale and competing edits, conflicting facts, provider outage/no-recipient routing, idempotency, and timezone rollover. Physical-device microphone and lifecycle interruption checks remain a pilot gate.

- Add decoding fixtures for Auth, Edge Functions, PostgREST, RPCs, legacy values, expired sessions, and malformed responses.
- Add deterministic fault injection for offline operation, timeouts, stale cache, repeated taps, microphone interruptions, expired authentication, database failure, provider outage, no recipient, conflicting edits, and timezone rollover.
- Add XCUIAutomation for:
  - Confirmed answer and Today timeline.
  - Planned and unconfirmed answer branches.
  - Ask Erica and caregiver acknowledgement.
  - Caregiver draft, preview, and confirmation.
  - Ambiguous-name clarification.
  - Urgent escalation.
  - Revoked or denied access.
- Diagnose the hosted simulator runner hang before UI automation becomes a release gate.

## Supervised Inbox Pilot

- Use fictional data or data explicitly approved for the pilot.
- Restrict the pilot to non-emergency questions.
- Require a named caregiver to keep the app open or check the inbox on a documented schedule.
- Assign a human monitor and manual escalation channel.
- Clearly state: “Help requests reach the caregiver inbox; out-of-app push alerts are not enabled.”
- Record creation, inbox appearance, acknowledgement, response, transfer, closure, missed checks, and participant feedback.
- Stop the pilot for unauthorized access, lost requests, misleading resident status, unsafe clinical wording, or failure of the manual fallback.
- Do not derive production response-time guarantees from the supervised pilot.

## Deferred APNs Certification

When paid Apple Developer membership is available:

- Enable Push Notifications capability and signing entitlements.
- Configure APNs key, team ID, bundle ID, environment, and backend secrets.
- Switch the selected environment from `inAppOnly` to `apns`.
- Verify token registration, rotation, revocation, sandbox/production separation, generic lock-screen content, provider rejection, and retry behavior.
- Run the complete resident-to-caregiver flow on physical devices.
- Require APNs certification before unattended pilots, out-of-app alert guarantees, production readiness, or Milestone 8.

## Test and Acceptance Criteria

- `inAppOnly` is the default and never presents a notification permission prompt.
- Resident help requests reach authorized available caregivers without an APNs endpoint.
- Realtime subscription and foreground refresh both recover current inbox state.
- Retry, fallback, transfer, idempotency, and authorization suites pass locally and in hosted development.
- Each question family has table-driven tests for confirmed, planned, missing/unconfirmed, conflicting, and unauthorized branches where applicable.
- Historical routine never becomes confirmation of today’s event.
- Future events are never described as completed.
- Expired, revoked, hidden, conflicting, or unrelated records cannot support an answer.
- Medication answers use only authorized administration records.
- Symptom answers never diagnose and use the configured escalation priority.
- Location answers enforce consent and include freshness wording.
- Duplicate escalation actions create one request.
- Ambiguous names request clarification rather than selecting a match.
- Accessibility audits have recorded evidence and no release-blocking resident-path defects.
- Existing APNs code remains buildable but inactive.
- APNs-dependent tests are explicitly marked deferred rather than silently omitted or reported as passing.

## Documentation and Milestone Status

- Update the milestone plan, README, and architecture documentation to distinguish:
  - Implemented in-app handoff.
  - Completed non-APNs reliability and authorization verification.
  - Twenty-question deterministic answer coverage.
  - Supervised inbox-only pilot.
  - Deferred APNs production certification.
- Correct stale test counts and remove duplicated tasks already implemented.
- Record Milestone 7 as complete only for supervised inbox-based readiness; keep production/unattended readiness and Milestone 8 blocked on APNs certification.

## Assumptions

- No Apple Developer Program purchase is required during this phase.
- The caregiver inbox is the supported durable delivery channel; APNs adds an out-of-app alert.
- The pilot is supervised, non-emergency, and makes no immediate-response promise.
- Security, retry, fallback, authorization, and transfer testing are not deferred.
- The answer service remains deterministic throughout Milestone 7.
- Historical routines are context, not evidence.
- Clinical, location, daily-care, and image data require their own authorization and consent.
- Image identification is available only with administrator-recorded resident consent, an explicit camera action, and supported on-device Vision classification. Captured images are not uploaded or retained.
