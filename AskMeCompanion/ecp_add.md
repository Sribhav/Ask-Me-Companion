# ECP Mock — Main Build Portions

## Purpose

The ECP mock will let Ask Me Companion develop and test an ECP-style integration before approved ECP credentials or a sandbox are available. It should imitate the external contract and failure behavior of ECP, while using fictional resident information only. The existing app should continue to work unchanged until the mock is explicitly selected through development configuration.

## Proposed flow

```text
Resident question
      ↓
Ask Me Companion / orchestrator
      ↓
CareRecordSource interface
      ↓
MockECPRecordSource
      ↓
Fictional ECP fixtures
      ↓
Normalized, resident-safe records
      ↓
Verified answer or caregiver handoff
```

The app and orchestrator should depend on a source-independent interface. Development can use the mock implementation, while a future production build can substitute an approved ECP adapter without changing resident views or answer rules.

## 1. Canonical records

Define internal records that are independent of ECP response formatting:

- Resident profile
- Resident contact or known person
- Care event
- Meal
- Visit
- Call or interaction
- Wake and sleep observation
- Medication-administration record
- Vital reading
- Source provenance and freshness

Each synchronized record should retain:

- Internal ID
- External ECP ID
- Resident ID
- Location or community ID
- Scheduled and actual timestamps
- Status: planned, completed, cancelled, corrected, or revoked
- Resident-visible summary
- Confirmation source and time
- Last-updated time
- Valid-until time
- Visibility and authorization flags

Medication and health records must remain protected categories. Their presence does not authorize the app to provide clinical advice.

## 2. Data-source contract

Create a protocol such as `CareRecordSource` with narrowly scoped operations:

```swift
protocol CareRecordSource: Sendable {
    func resident(id: String) async throws -> CareResident?
    func contacts(for residentID: String) async throws -> [CareContact]
    func careEvents(for residentID: String, on date: Date) async throws -> [CareEvent]
    func interactions(for residentID: String, on date: Date) async throws -> [CareInteraction]
    func medicationAdministrations(
        for residentID: String,
        on date: Date
    ) async throws -> [MedicationAdministration]
    func latestVitals(for residentID: String) async throws -> [VitalReading]
}
```

The orchestrator should receive only these authorized tools, not unrestricted access to the entire fixture store.

## 3. Mock ECP implementation

Add a `MockECPRecordSource` that:

- Loads fictional fixture records.
- Filters every query by resident ID.
- Applies the resident’s local date and timezone.
- Returns records in deterministic order.
- Supports configurable latency.
- Can simulate authorization failures, timeouts, server failures, and malformed responses.
- Allows a fixture to be updated, corrected, revoked, or deleted.
- Processes duplicate updates idempotently.
- Rejects older updates when a newer version is already stored.

Use dependency injection to select it:

```text
Local development → MockECPRecordSource
Automated tests   → InMemoryECPRecordSource
Staging           → Mock HTTP server or ECP sandbox
Production        → Approved ECPRecordSource
```

## 4. Fictional fixtures

Create a small, repeatable scenario for Maggie:

- Breakfast completed and confirmed.
- Dinner planned but not completed.
- A completed call with Beth.
- A planned visit from Beth.
- Confirmed wake-up time and usual wake-time baseline.
- A medication administration record.
- A completed activity.
- A recent interaction with Margaret.
- A current and a stale location example.
- One draft, one conflicting, and one revoked record.

Fixtures should include examples of missing and conflicting data. Never include real resident information, real credentials, or production identifiers.

An ECP-shaped care-charting fixture could look like:

```json
{
  "id": "care-1001",
  "residentId": "maggie-demo",
  "locationId": "community-demo",
  "type": "meal",
  "description": "Dinner",
  "scheduledAt": "2026-11-17T18:00:00-05:00",
  "completedAt": null,
  "status": "planned",
  "confirmedBy": null,
  "updatedAt": "2026-11-17T15:00:00-05:00"
}
```

## 5. Optional mock HTTP server

For end-to-end development, expose ECP-like endpoints:

```text
GET /residents/{residentID}
GET /residents/{residentID}/contacts
GET /locations/{locationID}/care-charting?date=YYYY-MM-DD
GET /residents/{residentID}/interactions?date=YYYY-MM-DD
GET /residents/{residentID}/medication-administrations?date=YYYY-MM-DD
GET /residents/{residentID}/vitals
```

The server should support test responses for:

- 200: valid response
- 401: expired or missing credentials
- 403: resident is outside the caller’s authorization
- 404: resident or record not found
- 429: rate limited
- 500/503: ECP unavailable
- Delayed response: timeout testing
- Invalid JSON: decoding and contract testing

The iOS app should not hold production ECP credentials. A future integration backend should own credentials and expose only resident-safe functions to the app.

## 6. Webhook simulator

Add a development-only sender for fictional events such as:

```text
resident.update
contact.update
careCharting.create
careCharting.update
careCharting.delete
vital.create
```

Webhook processing should verify a mock signature, store the external event ID, and be idempotent. Test duplicate delivery, an older event arriving after a newer event, and a missed webhook recovered through a later REST reconciliation.

## 7. Normalization and verification

Map ECP-shaped DTOs into the companion’s canonical records before the answer layer uses them. Do not generate answers directly from raw JSON.

Before a record supports a resident answer, verify:

1. It belongs to the authenticated resident.
2. The resident is permitted to see it.
3. It is confirmed and not a draft.
4. It has not been revoked or expired.
5. It is fresh enough for the question.
6. It does not conflict with another confirmed record.
7. Its category permits automated responses.

Medication, symptoms, and urgent questions should use stricter rules and offer caregiver escalation rather than inferred advice.

## 8. Orchestrator tools

Expose small tools such as:

```text
getConfirmedMeals(residentID, date)
getCompletedCareEvents(residentID, date)
getInteractions(residentID, person, date)
getMedicationAdministrationStatus(residentID, date)
getLatestVitalReadings(residentID)
createCaregiverQuestion(residentID, question)
```

Tool responses should include provenance, timestamps, and freshness. The model should be instructed to distinguish confirmed facts, possible context, and unknown information. Internal reasoning and unrelated records must not appear in the resident response.

## 9. Required mock scenarios

| Scenario | Expected behavior |
| --- | --- |
| Confirmed completed dinner | Return time and confirmation source |
| Dinner planned only | Say it has not happened yet |
| Missing dinner record | Cannot confirm; offer help |
| Confirmed recent call | Return caller and time |
| Ambiguous person name | Ask which person was intended |
| Wake records agree | Give a cautious factual comparison |
| Wake records conflict | Cannot confirm exact time |
| Medication recorded | Repeat the approved record only |
| Medication missing | Escalate to a caregiver |
| Tiredness report | Acknowledge; do not diagnose |
| Recent authorized location | Return location with update time |
| Stale location | Clearly state that it may have changed |
| Unauthorized location | Do not disclose it |
| Duplicate webhook | Apply the change once |
| Network timeout | Show a calm retry or help option |

## 10. Tests and completion criteria

Add tests for:

- Fixture decoding and ECP-to-canonical mapping.
- Resident and community isolation.
- Confirmation, expiration, revocation, and conflict filtering.
- Duplicate and out-of-order webhooks.
- Date and timezone boundaries.
- Authorization failures.
- Offline, timeout, rate-limit, server, and malformed-response errors.
- Medication and symptom escalation.
- Resident responses excluding staff-only metadata.
- Audit records identifying the source records consulted.

The first mock milestone is complete when a fictional resident can ask about a meal, visit, call, wake time, and medication record; the orchestrator receives only scoped mock results; unsafe or unsupported questions escalate; and the same tests can later run against an ECP sandbox adapter.
