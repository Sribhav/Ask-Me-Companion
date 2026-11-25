import assert from "node:assert/strict"
import test from "node:test"
import {
  classifyQuestion,
  decideQuestion,
  localDateKey,
  type CandidateEvent,
  type Confirmation,
} from "../_shared/decision.ts"

const now = new Date("2026-10-31T16:00:00Z")
const timezone = "America/New_York"

function event(overrides: Partial<CandidateEvent> = {}): CandidateEvent {
  return {
    id: "20000000-0000-0000-0000-000000000002",
    event_type: "meal",
    starts_at: "2026-10-31T16:00:00Z",
    ends_at: "2026-10-31T17:00:00Z",
    timezone_identifier: timezone,
    resident_summary: "Lunch is at noon.",
    resident_detail: "Soup and a sandwich are planned.",
    location: "Dining room",
    state: "confirmed",
    valid_until: "2026-11-01T04:00:00Z",
    resident_visible: true,
    completed: false,
    revision: 1,
    revoked_at: null,
    cancelled_at: null,
    ...overrides,
  }
}

function confirmation(overrides: Partial<Confirmation> = {}): Confirmation {
  return {
    event_id: "20000000-0000-0000-0000-000000000002",
    event_revision: 1,
    source_display_name: "Erica",
    confirmed_at: "2026-10-31T14:00:00Z",
    revoked_at: null,
    ...overrides,
  }
}

test("classifies medication-record questions before meal intents", () => {
  assert.equal(classifyQuestion("Did I take my lunch medication?"), "medication")
})

test("classifies the resident's expected answer questions", () => {
  assert.equal(classifyQuestion("What have I done today?"), "today")
  assert.equal(classifyQuestion("When is breakfast?"), "breakfast")
  assert.equal(classifyQuestion("When is lunch?"), "lunch")
  assert.equal(classifyQuestion("Did I have my dinner?"), "dinner")
  assert.equal(classifyQuestion("Did I wake up late?"), "wake")
  assert.equal(classifyQuestion("When did Beth call?"), "call")
  assert.equal(classifyQuestion("Did I take my medicine on time?"), "medication")
  assert.equal(classifyQuestion("Did I miss my medicine?"), "medicationUrgent")
})

test("matches dinner, wake, call, and medication records", () => {
  const dinner = event({ starts_at: "2026-10-31T22:15:00Z" })
  const wake = event({ event_type: "activity", starts_at: "2026-10-31T11:20:00Z", resident_summary: "You woke up at 7:20 AM." })
  const call = event({ event_type: "call", starts_at: "2026-10-31T14:30:00Z", resident_summary: "Beth called today at 10:30 AM." })
  const medication = event({ event_type: "medication", starts_at: "2026-10-31T12:05:00Z", resident_summary: "Medicine was given at 8:05 AM." })

  assert.equal(decideQuestion("dinner", [dinner], [confirmation()], now, timezone).reason, "exactMatch")
  assert.equal(decideQuestion("wake", [wake], [confirmation()], now, timezone).reason, "exactMatch")
  assert.equal(decideQuestion("call", [call], [confirmation()], now, timezone, "When did Beth call?").reason, "exactMatch")
  assert.equal(decideQuestion("medication", [medication], [confirmation()], now, timezone).reason, "exactMatch")
})

test("returns one current confirmed event", () => {
  const decision = decideQuestion("lunch", [event()], [confirmation()], now, timezone)
  assert.equal(decision.reason, "exactMatch")
  assert.equal(decision.selectedEvent?.resident_summary, "Lunch is at noon.")
})

test("lunch does not conflict with a confirmed dinner", () => {
  const dinnerID = "20000000-0000-0000-0000-000000000003"
  const decision = decideQuestion(
    "lunch",
    [
      event(),
      event({ id: dinnerID, starts_at: "2026-10-31T22:00:00Z", resident_summary: "Dinner is at 6:00 PM." }),
    ],
    [confirmation(), confirmation({ event_id: dinnerID })],
    now,
    timezone,
  )

  assert.equal(decision.reason, "exactMatch")
  assert.equal(decision.selectedEvent?.resident_summary, "Lunch is at noon.")
})

test("never promotes a draft to a confirmed answer", () => {
  const decision = decideQuestion(
    "visit",
    [event({ event_type: "visit", state: "draft", starts_at: "2026-10-31T19:00:00Z" })],
    [],
    now,
    timezone,
  )
  assert.equal(decision.reason, "unconfirmedFact")
})

test("rejects expired information", () => {
  const decision = decideQuestion(
    "lunch",
    [event({ valid_until: "2026-10-31T15:59:59Z" })],
    [confirmation()],
    now,
    timezone,
  )
  assert.equal(decision.reason, "expiredFact")
})

test("rejects conflicting confirmed facts", () => {
  const secondID = "20000000-0000-0000-0000-000000000099"
  const decision = decideQuestion(
    "lunch",
    [event(), event({ id: secondID, starts_at: "2026-10-31T16:30:00Z" })],
    [confirmation(), confirmation({ event_id: secondID })],
    now,
    timezone,
  )
  assert.equal(decision.reason, "conflictingFacts")
})

test("does not use an event from the resident's next local day", () => {
  const decision = decideQuestion(
    "lunch",
    [event({ starts_at: "2026-11-01T16:00:00Z" })],
    [confirmation()],
    now,
    timezone,
  )
  assert.equal(decision.reason, "noMatchingFact")
})

test("returns no match when no event exists", () => {
  const decision = decideQuestion("lunch", [], [], now, timezone)
  assert.equal(decision.reason, "noMatchingFact")
})

test("rejects a revoked event", () => {
  const decision = decideQuestion(
    "lunch",
    [event({ revoked_at: "2026-10-31T15:00:00Z" })],
    [confirmation()],
    now,
    timezone,
  )
  assert.equal(decision.reason, "unconfirmedFact")
})

test("rejects a revoked confirmation", () => {
  const decision = decideQuestion(
    "lunch",
    [event()],
    [confirmation({ revoked_at: "2026-10-31T15:00:00Z" })],
    now,
    timezone,
  )
  assert.equal(decision.reason, "unconfirmedFact")
})

test("clinical and unsupported questions require a person", () => {
  assert.equal(decideQuestion("clinical", [], [], now, timezone).reason, "clinicalQuestion")
  assert.equal(decideQuestion("unsupported", [], [], now, timezone).reason, "unsupportedQuestion")
})

test("formats local dates as stable ISO calendar keys", () => {
  assert.equal(localDateKey(new Date("2026-11-01T03:30:00Z"), timezone), "2026-10-31")
  assert.equal(localDateKey(new Date("2026-11-01T04:30:00Z"), timezone), "2026-11-01")
})

test("repeated decisions do not mutate source events", () => {
  const sourceEvent = event()
  const original = structuredClone(sourceEvent)
  const first = decideQuestion("lunch", [sourceEvent], [confirmation()], now, timezone)
  const second = decideQuestion("lunch", [sourceEvent], [confirmation()], now, timezone)
  assert.equal(first.reason, "exactMatch")
  assert.equal(second.reason, "exactMatch")
  assert.deepEqual(sourceEvent, original)
})
