# Milestone 7 Completion and Revised Milestone 8 Plan

## Summary

This plan completes the remaining Milestone 7 pilot and release gates and revises Milestone 8 around server-side LLM conversational orchestration.

The LLM may support general conversation, factual questions, ambiguity, clarification, and urgent escalation. The deterministic resident-answer architecture remains the safety boundary. Conversation memory is session-only.

## Milestone 7 — Remaining Work

The following work remains before pilot and production readiness:

- Complete the security and privacy review, including retention, device-compromise response, production-secret review, and cross-resident authorization verification.
- Perform and record a Supabase backup and restoration exercise.
- Run the complete resident-to-caregiver workflow in staging using the in-app inbox.
- Verify supported physical iPhones for speech recognition, synthesis, microphone interruption, background/foreground restoration, Dynamic Type, VoiceOver, Reduce Motion, and contrast.
- Conduct a supervised, non-emergency inbox pilot with a named caregiver monitor and documented manual escalation path.
- Track pilot issues with owner, severity, resolution, and release-blocking status.
- Update the README and architecture documentation to reconcile stale test counts and distinguish implemented in-app handoff, deferred APNs certification, deterministic twenty-question coverage, supervised pilot readiness, and Milestone 8 readiness.
- Keep APNs production certification deferred until paid Apple Developer signing, provider credentials, physical-device push testing, rejection handling, and retry verification are available.
- Do not begin production Milestone 8 rollout until the Milestone 7 pilot gate passes.

## Milestone 8 — Conversational LLM Architecture

### Conversational routing

Add a server-owned conversational orchestration layer between the resident utterance and the existing verified services.

The LLM must classify each turn into one of these routes:

```text
chat
information request
clarification required
urgent escalation
unsupported or unsafe request
```

Examples:

- “Breakfast was nice today.” → conversational chat.
- “What did I have for breakfast?” → factual information request.
- “Tell me about breakfast.” → clarification or contextual summary.
- “Tell me about my day.” → Today summary request.
- “What am I doing next?” → next-event request.
- “I feel dizzy.” → urgent escalation.
- “I had breakfast at eight.” → conversation only; never create a care record automatically.

### Typed query plans

The LLM must return a versioned typed route or query plan, never SQL or unrestricted database instructions.

Plans must use an allowlist covering the existing deterministic question families, including:

- meal status;
- wake and sleep observations;
- medication administration;
- calls and visits;
- appointments and activities;
- daily-care records;
- person and item locations;
- current location;
- date and time;
- Today summaries;
- hydration and help requests;
- image-question handoff.

The server validates intent, entities, dates, resident timezone, permissions, and required capabilities before any data lookup.

### Existing deterministic services remain authoritative

Accepted query plans must map to existing server-owned functions or repository methods.

The verification pipeline continues to enforce:

- resident and device scope;
- active access grants and capabilities;
- confirmation state;
- completion state;
- freshness;
- visibility;
- revocation and expiration;
- conflicts;
- consent;
- clinical and urgent escalation rules.

The LLM receives only a resident-safe verified-facts envelope. It must not receive raw tables, audit records, unrestricted text, staff-only columns, credentials, or cross-resident data.

### Response composition

Use controlled response templates initially for all factual answers.

After evaluation thresholds are met, permit the LLM to compose resident-facing wording only from the verified-facts envelope and approved safety instructions.

Every response must preserve:

- confirmation provenance;
- planned-versus-completed distinctions;
- honest uncertainty;
- freshness wording;
- resident-safe language;
- the existing caregiver handoff path.

Fall back to deterministic templates when the LLM is unavailable, times out, returns invalid structured output, produces unsafe wording, or fails grounding validation.

### Session-only conversation memory

Conversation context exists only for the active app session.

It may contain recent turns needed for follow-up questions such as:

- “When is lunch?”
- “What about dinner?”
- “Who confirmed that?”

It must not create durable resident memories, inferred preferences, medical conclusions, or care records.

Clear session context when the resident exits the conversation, signs out, changes resident context, or the session expires.

### Server-side deployment

The LLM call, provider credentials, policy validation, prompt/version management, query-plan validation, and audit metadata remain server-side.

The iOS app continues sending utterances through the existing authenticated resident-safe service boundary and receives only:

- route state;
- clarification prompt;
- resident-safe answer;
- help-request status;
- retry or fallback state.

Store staff-only metadata such as model version, prompt version, route version, query-plan version, verification source references, latency, and outcome. Do not expose hidden reasoning to residents.

## Interfaces and Data Contracts

Add versioned contracts for:

- conversational turn request;
- route classification result;
- typed query plan;
- verified-facts envelope;
- resident-safe composed response;
- clarification request;
- fallback and escalation result.

All contracts must reject unknown fields, invalid enum values, unsupported intents, invalid dates, excessive ranges, missing required entities, and cross-resident references.

Extend the existing `CompanionService` boundary rather than allowing SwiftUI views to call the LLM directly. Preserve the current deterministic `ask` path as a fallback and comparison baseline.

## Testing and Acceptance Criteria

Add automated tests for:

- conversational statements versus factual questions;
- breakfast conversation versus breakfast lookup;
- “tell me about my day” versus “what am I doing next?”;
- follow-up questions using session context;
- ambiguous meals, names, dates, and pronouns;
- unsupported and unsafe requests;
- urgent symptom and medication escalation;
- planned versus completed events;
- historical routines not being treated as today’s evidence;
- revoked, expired, hidden, conflicting, stale, and unauthorized data;
- prompt injection and data-exfiltration attempts;
- cross-resident and cross-role query attempts;
- malformed or extra fields in model output;
- LLM timeout, provider failure, unavailable model, and invalid response;
- deterministic fallback behavior;
- duplicate help-request idempotency;
- session-memory clearing;
- resident DTO privacy;
- latency and accessibility on supported physical devices.

Milestone 8 is complete only when:

- the LLM cannot execute or generate arbitrary SQL;
- all data access remains authorization- and RLS-controlled;
- every factual claim is supported by the verified-facts envelope;
- unsafe, uncertain, clinical, conflicting, revoked, expired, and unauthorized cases fail closed;
- conversational chat remains available without fabricating resident facts;
- deterministic answers and caregiver escalation remain operational during LLM outages;
- supervised and offline evaluations meet approved intent, grounding, privacy, latency, and escalation thresholds.

## Assumptions and Defaults

- Milestone 7 content covers unfinished work only.
- Milestone 8 uses server-side LLM orchestration.
- Conversation memory is session-only.
- The deterministic classifier, verified-answer functions, RLS, and caregiver handoff remain mandatory fallbacks and safety controls.
- No durable memory, unrestricted chat over resident records, autonomous diagnosis, arbitrary SQL, or model-controlled authorization is included.
- APNs certification remains separate from the in-app conversational milestone and remains deferred until the required Apple and provider setup is complete.
