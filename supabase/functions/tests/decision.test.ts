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
    actual_occurrence_at: null,
    completed_at: null,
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
  assert.equal(classifyQuestion("What time is it?"), "dateTime")
  assert.equal(classifyQuestion("Did I go to the garden today?"), "activity")
  assert.equal(classifyQuestion("I am feeling tired. Why?"), "clinical")
  assert.equal(classifyQuestion("When is my appointment?"), "appointment")
  assert.equal(classifyQuestion("Where are my glasses?"), "personalItem")
  assert.equal(classifyQuestion("Did I sleep well last night?"), "sleep")
  assert.equal(classifyQuestion("Did I get dressed today?"), "dailyCare")
  assert.equal(classifyQuestion("Where is Margaret now?"), "personLocation")
  assert.equal(classifyQuestion("I am thirsty"), "hydration")
  assert.equal(classifyQuestion("Can I have some water?"), "hydration")
  assert.equal(classifyQuestion("What am I doing next?"), "nextEvent")
  assert.equal(classifyQuestion("Who is looking after me?"), "caregiverCurrent")
  assert.equal(classifyQuestion("Who is looking after me next?"), "caregiverNext")
  assert.equal(classifyQuestion("Who is my nurse?"), "caregiverCurrent")
})

test("hydration questions always require caregiver assistance", () => {
  const decision = decideQuestion("hydration", [event()], [confirmation()], now, timezone)
  assert.equal(decision.reason, "noMatchingFact")
  assert.equal(decision.selectedEvent, null)
  assert.equal(decision.checks[0].type, "hydrationSafety")
})

test("next-event questions select the earliest safe confirmed future event", () => {
  const laterID = "20000000-0000-0000-0000-000000000080"
  const hiddenID = "20000000-0000-0000-0000-000000000081"
  const earliest = event({
    starts_at: "2026-10-31T17:00:00Z",
    ends_at: "2026-10-31T18:00:00Z",
    resident_summary: "Chair yoga is planned next.",
  })
  const later = event({ id: laterID, starts_at: "2026-10-31T19:00:00Z" })
  const hidden = event({ id: hiddenID, starts_at: "2026-10-31T16:30:00Z", resident_visible: false })
  const decision = decideQuestion(
    "nextEvent",
    [later, hidden, earliest],
    [confirmation(), confirmation({ event_id: laterID }), confirmation({ event_id: hiddenID })],
    now,
    timezone,
  )
  assert.equal(decision.reason, "exactMatch")
  assert.equal(decision.selectedEvent?.id, earliest.id)
})

test("next-event questions reject unconfirmed, cancelled, and completed events", () => {
  const cancelledID = "20000000-0000-0000-0000-000000000082"
  const completedID = "20000000-0000-0000-0000-000000000083"
  const decision = decideQuestion(
    "nextEvent",
    [
      event({ state: "draft", starts_at: "2026-10-31T17:00:00Z" }),
      event({ id: cancelledID, starts_at: "2026-10-31T18:00:00Z", cancelled_at: now.toISOString() }),
      event({ id: completedID, starts_at: "2026-10-31T19:00:00Z", completed: true }),
    ],
    [confirmation(), confirmation({ event_id: cancelledID }), confirmation({ event_id: completedID })],
    now,
    timezone,
  )
  assert.equal(decision.reason, "noMatchingFact")
  assert.equal(decision.selectedEvent, null)
})

test("matches a confirmed named person-location observation", () => {
  const observation = event({
    event_type: "personLocation",
    resident_summary: "The latest update says Margaret was in the activity room at 2:10 PM. She may have moved since then.",
    location: "Activity room",
  })

  const decision = decideQuestion(
    "personLocation",
    [observation],
    [confirmation()],
    now,
    timezone,
    "Where is Margaret now?",
  )

  assert.equal(decision.reason, "exactMatch")
  assert.equal(decision.selectedEvent?.location, "Activity room")
})

test("matches confirmed sleep and daily-care records", () => {
  const sleep = event({ event_type: "sleep", resident_summary: "The sleep record shows you woke twice." })
  const careID = "20000000-0000-0000-0000-000000000097"
  const care = event({ id: careID, event_type: "dailyCare", resident_summary: "You got dressed at 8:30 AM." })

  assert.equal(decideQuestion("sleep", [sleep], [confirmation()], now, timezone).reason, "exactMatch")
  assert.equal(
    decideQuestion("dailyCare", [care], [confirmation({ event_id: careID })], now, timezone).reason,
    "exactMatch",
  )
})

test("matches confirmed appointment and personal-item records", () => {
  const appointment = event({ event_type: "appointment", resident_summary: "Your appointment is at 2:30 PM." })
  const itemID = "20000000-0000-0000-0000-000000000098"
  const item = event({
    id: itemID,
    event_type: "personalItem",
    resident_summary: "Your glasses were placed on the bedside table.",
  })

  assert.equal(decideQuestion("appointment", [appointment], [confirmation()], now, timezone).reason, "exactMatch")
  assert.equal(
    decideQuestion("personalItem", [item], [confirmation({ event_id: itemID })], now, timezone).reason,
    "exactMatch",
  )
})

test("matches a confirmed named activity without using the wake observation", () => {
  const garden = event({
    event_type: "activity",
    starts_at: "2026-10-31T13:45:00Z",
    resident_summary: "You sat in the garden with Margaret.",
    location: "Garden",
    completed: true,
  })
  const wake = event({
    id: "20000000-0000-0000-0000-000000000099",
    event_type: "activity",
    starts_at: "2026-10-31T11:20:00Z",
    resident_summary: "You woke up at 7:20 AM.",
    completed: true,
  })
  const decision = decideQuestion(
    "activity",
    [wake, garden],
    [confirmation(), confirmation({ event_id: wake.id })],
    now,
    timezone,
    "Did I go to the garden today?",
  )

  assert.equal(decision.reason, "exactMatch")
  assert.equal(decision.selectedEvent?.id, garden.id)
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

test("timezone rollover keeps events on the resident's local calendar day", () => {
  const beforeMidnight = new Date("2026-11-01T03:59:59Z")
  const afterMidnight = new Date("2026-11-01T04:00:01Z")
  assert.equal(localDateKey(beforeMidnight, "America/New_York"), "2026-10-31")
  assert.equal(localDateKey(afterMidnight, "America/New_York"), "2026-11-01")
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
