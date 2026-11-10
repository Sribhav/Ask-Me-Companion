# Ask Me Companion: Five-Week MVP Plan

## Planning assumptions

- Team size: 1 person
- Honest availability: 10 hours per week
- Build window: Weeks 10–12
- Build capacity: 1 person × 10 hours/week × 3 weeks = 30 hours
- Planning buffer: Every task estimate is multiplied by 3 for integration, debugging, testing, and unfamiliar work.
- Weeks 13–14 are reserved for stabilization, user testing, demo preparation, and the pitch—not new feature development.
- This plan starts from the current working SwiftUI prototype rather than treating the project as a new build.

If actual availability is lower than 10 hours per week, the first cut will be caregiver event-creation polish; the app will use a fixed, fictional demo day instead.

## AI-assisted scope review

An AI assistant was used to pressure-test the scope against a one-person, 30-hour build capacity. The recommendation adopted here is to avoid a production Supabase deployment, authentication, push notifications, and generative-AI answers during this five-week window. Those items form a tightly coupled backend project that would consume the schedule before the resident workflow was dependable.

AI may continue to assist with task breakdowns, bounded coding suggestions, test-case review, and debugging. The developer remains responsible for reviewing code, validating behavior, and making final product decisions.

The MVP does not use generative AI at runtime. Answers come from confirmed structured records and deterministic verification rules. This is intentional: an invented answer is more harmful than an honest “I don’t know yet” response for this use case.

# 1. MVP Scope and Cut List

## Core problem and target user

Older adults experiencing memory difficulty may repeatedly need simple, trustworthy answers about their day without navigating a complex schedule. Ask Me Companion gives a resident such as Maggie a calm voice-or-touch interface that answers only from caregiver-confirmed information and directs her to a person when it cannot safely answer.

The secondary user is a caregiver who prepares and confirms the resident’s daily information on the same test device before use.

## Must-Have 1: Ask a question by voice or typing

The resident can open the app, speak a short question, see the recognized words, and submit it. If microphone or speech permission is unavailable, the resident can type or select a large suggested prompt.

Why it is essential: The target user may not be comfortable navigating menus or typing long questions. Without a low-friction way to ask, the product does not provide its core benefit.

Done means:

- The opening state is screen 1 from the resident reference.
- Recognized text appears in the screen 2 presentation.
- Loading/resolving feedback is visible.
- Empty input and repeated submission are prevented.
- Permission denial and recognition failure expose a typed fallback.
- Speech capture stops when leaving the active flow or backgrounding the app.
- The flow is exercised on a physical iPhone.

## Must-Have 2: Show only a confirmed, resident-safe answer

The app resolves a supported question against local confirmed records and displays only the answer intended for Maggie. Draft, revoked, expired, conflicting, missing, and clinical information produces a safe escalation response rather than a guessed answer.

Why it is essential: Trust is the differentiator. If the app invents an answer or exposes its internal reasoning, it could confuse the resident and undermine the entire product.

Done means:

- Confirmed questions return approved wording and safe provenance.
- Unsupported or unsafe questions say the app cannot confirm an answer.
- “Read again” repeats the exact displayed answer.
- Staff-only reasoning and record identifiers never appear in resident UI or encoded resident DTOs.
- Error states offer retry, typed input, or human help.
- Unit tests cover confirmed, unconfirmed, revoked, conflicting, and clinical cases.

## Must-Have 3: Show “Today so far”

The resident can open the screen 4-style timeline and see only completed, confirmed, resident-visible events in chronological order.

Why it is essential: Reviewing the day is one of the two primary resident jobs, alongside asking a question. It provides reassurance even when the resident does not know what to ask.

Done means:

- Only eligible events appear.
- Draft, future, hidden, expired, and revoked events do not appear.
- An empty state is understandable.
- Event time, summary, and confirmation source are readable at large text sizes.
- The view works without network access because the MVP database is local.

## Must-Have 4: Caregiver-prepared local day and human fallback

Before the resident uses the app, a caregiver can create and confirm a small set of local events. When the app cannot answer, it provides a direct human fallback such as calling the configured caregiver; it must not falsely claim that a notification was delivered.

Why it is essential: The resident experience needs real, changeable information rather than only hardcoded screenshots. Unanswered questions also need an honest next step.

Done means:

- The caregiver can create a draft, review it, confirm it, and revoke it.
- Changes affect subsequent resident answers and Today.
- Fictional demo data can be restored quickly.
- The resident can initiate a configured phone call or receive clear instructions to ask someone nearby.
- If no phone number is configured, the app does not show a broken call action.
- The prototype never labels a simulated local request as delivered or seen.

## Features deliberately not built in this window

### Production Supabase backend, authentication, and RLS

This includes hosted events, resident-device provisioning, caregiver accounts, database migrations, Row Level Security policies, Edge Functions, audit operations, and production backup procedures. It is a security-sensitive platform effort, not one small feature. Attempting it now would displace physical-device testing of the resident workflow.

The existing async service contract and configuration boundary will remain so Supabase can replace the local service later.

### Push notifications and caregiver acknowledgement

Real APNs delivery requires server credentials, device-token management, recipient authorization, retries, failure tracking, and separate delivery and acknowledgement states. The MVP will use an honest call fallback instead of pretending a local request reached a caregiver.

### Generative-AI answers

A language model could classify broader questions or rewrite responses, but safe grounding, privacy review, prompt evaluation, latency handling, and hallucination testing do not fit the schedule. Deterministic rules cover the narrow demo questions and fail safely.

### Multiple residents, remote collaboration, and conflict resolution

The MVP supports one fictional resident and one local caregiver workflow. Multi-user permissions, optimistic concurrency, event revision history, and competing edits belong in the backend phase.

### Other deferred ideas

Live location, ETA, ambient listening, sensors, medical advice, jazz controls, and external photos are not required to prove the core value and add privacy, safety, or platform complexity.

# 2. Build Approach and Architecture

## Approach A: Extend the native SwiftUI prototype with AI-assisted development

This approach keeps the working SwiftUI views, Apple Speech integration, SwiftData store, deterministic answer verifier, and dependency-injected service boundary. AI assistance is used for planning, bounded code changes, test review, and debugging. Every change is compiled, inspected, and tested by the developer.

Advantages:

- Reuses the largest amount of completed work.
- Supports native speech, accessibility, and physical-device testing.
- Works offline and avoids backend credentials during the pilot.
- Keeps future Supabase integration possible through the async service protocol.

Disadvantages:

- The caregiver must prepare data locally.
- There is no remote notification or multi-device collaboration.
- Local rule coverage remains intentionally narrow.

## Approach B: Build the Supabase cloud workflow now

This approach would add Supabase Auth, RLS, hosted data, Edge Functions, caregiver accounts, and APNs before the demo.

Advantages:

- Closer to the eventual production architecture.
- Enables multiple devices and real remote handoff.
- Provides server-owned authorization and decision logging.

Disadvantages:

- Security and integration work is larger than the available capacity.
- A partial implementation could create misleading security or delivery claims.
- Backend debugging would reduce resident usability and accessibility testing.
- It introduces several external failure points into the final demo.

## Chosen approach

Approach A is the best fit for one person and three build weeks. It delivers the core user value—a calm, trustworthy answer and day review—using an architecture that already builds. The local implementation is a valid usability MVP: it tests whether residents understand and trust the interaction before investment in production infrastructure.

## Architecture sketch

~~~text
Caregiver on test device
  | creates/confirms local events
  v
SwiftUI caregiver mode
  |
  v
AppModel -----> CompanionService interface
                    |
                    v
             LocalCompanionService
                    |
                    +----> SwiftData / local SQLite
                    |       events, confirmations,
                    |       decisions, help/audit records
                    |
                    +----> deterministic verification rules

Resident
  |
  +---- speaks ----> Apple Speech recognition
  |                       |
  +---- types/prompts -----+
                          v
                    SwiftUI resident views
                          |
                       AppModel
                          |
                  CompanionService
                          |
                  Resident-safe DTO
                          |
          confirmed answer / Today / safe fallback

Human fallback ----> configured phone call or nearby-person instruction

Planning/coding AI ----> scope review, code suggestions, test ideas
                         (not in the resident runtime data path)
~~~

# 3. Task and Capacity Plan

The estimates below are remaining effort from the current prototype. Base hours are expected hands-on implementation time. Buffered hours apply the required 3× planning buffer.

| Must-Have | Actionable task | Base hours | Buffered hours |
| --- | --- | ---: | ---: |
| All | Freeze the one-resident demo scenario, supported questions, acceptance checklist, and caregiver contact behavior. | 1.0 | 3.0 |
| Caregiver data | Complete the local draft → preview → confirm/revoke workflow and ensure reset-demo behavior is reliable. | 1.5 | 4.5 |
| Ask | Harden voice and typed submission: permission denial, empty input, duplicate taps, background stop, and resolving state. | 1.25 | 3.75 |
| Answer | Finish resident-safe answers, exact read-again behavior, retry/error presentation, and contract privacy tests. | 1.25 | 3.75 |
| Today | Add or verify empty-state behavior, chronological filtering, large-text layout, and confirmation provenance. | 1.0 | 3.0 |
| Human fallback | Replace simulated-delivery claims with a configured call action and no-number fallback. | 1.0 | 3.0 |
| Quality | Add focused unit/UI smoke tests, run accessibility checks, test on a physical iPhone, and fix blockers. | 2.0 | 6.0 |
| All | Update reset instructions and prepare a repeatable two-minute demo script. | 0.5 | 1.5 |
|  | Total planned work | 9.5 | 28.5 |

## Capacity check

~~~text
Build capacity:
1 person × 10 honest hours/week × 3 build weeks = 30 hours

Buffered task total:
9.5 base hours × 3 = 28.5 hours

Remaining build contingency:
30 - 28.5 = 1.5 hours
~~~

The plan fits, but narrowly. The 3× buffer already reserves most of the time for integration and debugging. No feature may be added after this scope is accepted.

If availability is actually 8 hours per week, capacity falls to 24 hours and this plan does not fit. In that case:

1. Use the fixed fictional demo day rather than polishing caregiver creation.
2. Keep only confirm/revoke and reset-demo controls.
3. Reduce automated UI work to one resident happy-path smoke test plus manual accessibility checks.

Those cuts remove approximately 4.5–6 buffered hours.

# 4. Five-Week Roadmap and Risks

## Week 10: Core build—question to answer

Goal: Demonstrate the main resident workflow end to end using local confirmed data.

- Freeze the demo scenario and supported questions.
- Harden speech permission and typed fallback.
- Prevent empty and duplicate submissions.
- Verify recognized text appears in screen 2.
- Verify resolving leads to a resident-safe answer.
- Confirm internal reasoning is absent from resident output.
- Run the workflow on a physical iPhone.

Exit criterion: A fresh install can answer “When is lunch?” from a confirmed local record by voice and by typing.

## Week 11: Today, caregiver data, and human fallback

Goal: Make local information changeable and complete both primary resident paths.

- Complete caregiver draft, preview, confirmation, and revocation.
- Verify caregiver changes affect answers and Today.
- Finish Today filtering and empty state.
- Add the configured call fallback.
- Remove or relabel simulated notification status.
- Verify demo reset restores the fictional day.

Exit criterion: A caregiver can change a fact, and the resident sees the correct result without restarting or editing code.

## Week 12: Finish Must-Haves and feature freeze

Goal: Close functional gaps and stop adding features.

- Finish answer error/retry and exact read-again behavior.
- Add focused tests for verification and DTO privacy.
- Add one critical UI smoke path if test infrastructure permits.
- Test large text, VoiceOver, denied permissions, backgrounding, and repeated taps.
- Resolve release-blocking defects.
- Declare feature freeze at the end of the week.

Exit criterion: All four Must-Haves meet their done definitions. Any incomplete nonessential item is cut rather than carried into Week 13.

## Week 13: Test, fix, and polish

Goal: Improve reliability without expanding scope.

- Conduct two or three short usability sessions if representative users are available.
- Record task completion, confusion points, and failures.
- Fix crashes, misleading wording, inaccessible controls, and broken critical paths.
- Verify the demo on the exact presentation device and OS.
- Update documentation and known limitations.

Exit criterion: No known critical defect blocks the happy path or safe fallback.

## Week 14: Final verification, demo readiness, and pitch

Goal: Make the project easy to demonstrate and explain.

- Run the acceptance checklist from a clean demo reset.
- Rehearse the two-minute demo.
- Prepare a backup screen recording.
- Prepare architecture, scope, cut-list, safety, and next-step slides.
- Clearly distinguish what is real, local, simulated, and deferred.
- Stop changing code except for a demo-blocking defect.

Exit criterion: The live demo and backup recording show voice/typed asking, a confirmed answer, Today, and an honest human fallback.

## Top risks and fallback plans

| Risk | Early warning sign | Specific fallback |
| --- | --- | --- |
| Speech recognition is unreliable in the demo environment. | Transcripts are often wrong, permission prompts recur, or recognition takes more than a few seconds on the target phone. | Keep typed input and prompt buttons available; use a quiet location; demonstrate one rehearsed phrase; keep a typed backup path and screen recording ready. |
| Scope expands into Supabase, notifications, or generalized AI. | By mid-Week 10, time is being spent on accounts, RLS, APNs, prompt engineering, or new packages instead of the local resident path. | Freeze cloud work, return to LocalCompanionService, document production architecture as next-phase work, and judge every task against the four Must-Haves. |
| Testing or device integration consumes the schedule. | The test plan still discovers zero tests, builds become unstable, or physical-device behavior differs by the end of Week 11. | Prioritize physical-device acceptance tests and unit-test compilation; time-box test-plan repair; drop caregiver polish before safe error behavior; use a verified backup recording. |

## Failure policy

If something fails, the app and team respond visibly and honestly:

- Speech failure → typed input and prompt buttons.
- Missing or conflicting information → “I can’t confirm that yet” and human fallback.
- Local database failure → reset fictional demo data; if recovery fails, use the backup recording.
- No caregiver phone number → instruction to ask someone nearby, not a broken call button.
- Test automation failure → time-box diagnosis, then execute and document the same acceptance cases manually on the physical device.
- Late noncritical bug → document it and leave code frozen rather than introduce a risky rewrite.

## MVP success criteria

The MVP succeeds if a real test user can, without coaching:

1. Ask a supported question by voice or typing.
2. Understand the confirmed answer or honest inability to answer.
3. Review confirmed events from today.
4. Reach an understandable human-help option.
5. Complete those actions without seeing backend reasoning, draft information, or a false delivery claim.

A production cloud backend is the next phase only after this local MVP demonstrates that residents can use and trust the interaction.
