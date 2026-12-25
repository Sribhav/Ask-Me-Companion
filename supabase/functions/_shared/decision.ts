export type QuestionIntent =
  | "lunch"
  | "breakfast"
  | "dinner"
  | "wake"
  | "call"
  | "activity"
  | "appointment"
  | "personalItem"
  | "sleep"
  | "dailyCare"
  | "personLocation"
  | "hydration"
  | "caregiverCurrent"
  | "caregiverNext"
  | "nextEvent"
  | "medication"
  | "medicationUrgent"
  | "visit"
  | "today"
  | "location"
  | "dateTime"
  | "clinical"
  | "unsupported"

export type DecisionReason =
  | "exactMatch"
  | "clinicalQuestion"
  | "unsupportedQuestion"
  | "noMatchingFact"
  | "unconfirmedFact"
  | "expiredFact"
  | "conflictingFacts"

export type CandidateEvent = {
  id: string
  event_type: string
  starts_at: string
  ends_at: string
  timezone_identifier: string
  resident_summary: string
  resident_detail: string | null
  location: string | null
  state: string
  valid_until: string
  resident_visible: boolean
  completed: boolean
  actual_occurrence_at: string | null
  completed_at: string | null
  revision: number
  revoked_at: string | null
  cancelled_at: string | null
}

export type Confirmation = {
  event_id: string
  event_revision: number
  source_display_name: string
  confirmed_at: string
  revoked_at: string | null
}

export type DecisionResult = {
  intent: QuestionIntent
  reason: DecisionReason
  selectedEvent: CandidateEvent | null
  matchedEventIDs: string[]
  confirmation: Confirmation | null
  checks: Array<{ type: string; result: "passed" | "failed"; detail: string }>
}

const clinicalTerms = [
  "medication", "medicine", "pill", "dose", "pain", "hurt", "dizzy",
  "fell", "fall", "bleeding", "breath", "doctor", "nurse", "emergency", "tired", "fatigue",
]

export function classifyQuestion(question: string): QuestionIntent {
  const normalized = question.toLocaleLowerCase("en-US")
  const asksAboutCaregiver = normalized.includes("looking after me") ||
    normalized.includes("taking care of me") || normalized.includes("my caregiver") ||
    normalized.includes("my nurse")
  if (asksAboutCaregiver && normalized.includes("next")) return "caregiverNext"
  if (asksAboutCaregiver) return "caregiverCurrent"
  const isMedicationQuestion = normalized.includes("medicine") || normalized.includes("medication") ||
    normalized.includes("pill") || normalized.includes("dose")
  if (isMedicationQuestion && ["miss", "missed", "late", "wrong", "urgent", "right now", "help now"]
    .some((term) => normalized.includes(term))) return "medicationUrgent"
  if (isMedicationQuestion) return "medication"
  if (clinicalTerms.some((term) => normalized.includes(term))) return "clinical"
  if (["thirsty", "water", "drink"].some((term) => normalized.includes(term))) return "hydration"
  if (normalized.includes("doing next") || normalized.includes("what is next") ||
      normalized.includes("what's next") || normalized.includes("next activity") ||
      normalized.includes("next event")) return "nextEvent"
  if (normalized.includes("dinner") || normalized.includes("supper")) return "dinner"
  if (normalized.includes("wake up") || normalized.includes("woke up") ||
      normalized.includes("wake late") || normalized.includes("woke late")) return "wake"
  if (normalized.includes(" call") || normalized.includes("called")) return "call"
  if (normalized.includes("lunch") || normalized.includes("noon")) return "lunch"
  if (normalized.includes("breakfast") || normalized.includes("eat") || normalized.includes("ate")) return "breakfast"
  if (normalized.includes("garden") || normalized.includes("activity")) return "activity"
  if (normalized.includes("appointment")) return "appointment"
  if (normalized.includes("glasses") || normalized.includes("hearing aid")) return "personalItem"
  if (normalized.includes("sleep") || normalized.includes("slept")) return "sleep"
  if (normalized.includes("shower") || normalized.includes("dressed") ||
      normalized.includes("get dressed")) return "dailyCare"
  if ((normalized.includes("where is") || normalized.includes("where's")) &&
      !normalized.includes("where am i")) return "personLocation"
  if (normalized.includes("beth") || normalized.includes("visit") || normalized.includes("coming")) return "visit"
  if (normalized.includes("today") || normalized.includes("done so far")) return "today"
  if (normalized.includes("where am i") || normalized.includes("my room") || normalized.includes("location")) return "location"
  if (normalized.includes("what time is it") || normalized.includes("what day is it") ||
      normalized.includes("what is the date")) return "dateTime"
  return "unsupported"
}

export function localDateKey(date: Date, timezoneIdentifier: string): string {
  const parts = new Intl.DateTimeFormat("en-US", {
    timeZone: timezoneIdentifier,
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).formatToParts(date)
  const value = (type: Intl.DateTimeFormatPartTypes) =>
    parts.find((part) => part.type === type)?.value ?? ""
  return `${value("year")}-${value("month")}-${value("day")}`
}

function localHour(date: Date, timezoneIdentifier: string): number {
  const hour = new Intl.DateTimeFormat("en-US", {
    timeZone: timezoneIdentifier,
    hour: "2-digit",
    hourCycle: "h23",
  }).format(date)
  return Number(hour)
}

export function decideQuestion(
  intent: QuestionIntent,
  events: CandidateEvent[],
  confirmations: Confirmation[],
  now: Date,
  timezoneIdentifier: string,
  question = "",
): DecisionResult {
  if (intent === "hydration") {
    return {
      intent,
      reason: "noMatchingFact",
      selectedEvent: null,
      matchedEventIDs: [],
      confirmation: null,
      checks: [{
        type: "hydrationSafety",
        result: "failed",
        detail: "A caregiver must check assistance needs and applicable fluid restrictions",
      }],
    }
  }
  if (intent === "clinical" || intent === "medicationUrgent" || intent === "unsupported" || intent === "today" || intent === "location") {
    const reason = intent === "clinical" || intent === "medicationUrgent"
      ? "clinicalQuestion"
      : "unsupportedQuestion"
    return {
      intent,
      reason,
      selectedEvent: null,
      matchedEventIDs: [],
      confirmation: null,
      checks: [{ type: "intent", result: "failed", detail: reason }],
    }
  }

  if (intent === "nextEvent") {
    const candidates = events.filter((event) => new Date(event.starts_at) > now)
    const currentConfirmations = confirmations.filter((confirmation) => confirmation.revoked_at === null)
    const verified = candidates.filter((event) =>
      new Date(event.valid_until) >= now &&
      event.state === "confirmed" &&
      event.resident_visible &&
      !event.completed &&
      event.revoked_at === null &&
      event.cancelled_at === null &&
      currentConfirmations.some((confirmation) =>
        confirmation.event_id === event.id && confirmation.event_revision === event.revision
      )
    ).sort((left, right) =>
      new Date(left.starts_at).getTime() - new Date(right.starts_at).getTime()
    )
    const selectedEvent = verified[0] ?? null
    const selectedConfirmation = selectedEvent
      ? currentConfirmations.find((confirmation) =>
        confirmation.event_id === selectedEvent.id && confirmation.event_revision === selectedEvent.revision
      ) ?? null
      : null
    return {
      intent,
      reason: selectedEvent ? "exactMatch" : "noMatchingFact",
      selectedEvent,
      matchedEventIDs: selectedEvent ? [selectedEvent.id] : [],
      confirmation: selectedConfirmation,
      checks: [{
        type: "nextConfirmedEvent",
        result: selectedEvent ? "passed" : "failed",
        detail: selectedEvent ? "Selected the earliest safe future event" : "No safe future event",
      }],
    }
  }

  const currentLocalDate = localDateKey(now, timezoneIdentifier)
  const expectedType = intent === "visit"
    ? "visit"
    : intent === "wake"
    ? "activity"
    : intent === "call"
    ? "call"
    : intent === "medication"
    ? "medication"
    : intent === "activity"
    ? "activity"
    : intent === "appointment"
    ? "appointment"
    : intent === "personalItem"
    ? "personalItem"
    : intent === "sleep"
    ? "sleep"
    : intent === "dailyCare"
    ? "dailyCare"
    : intent === "personLocation"
    ? "personLocation"
    : "meal"
  const callName = intent === "call" ? callSubject(question) : null
  const candidates = events.filter((event) => {
    if (event.event_type !== expectedType) return false
    if (localDateKey(new Date(event.starts_at), timezoneIdentifier) !== currentLocalDate) return false
    if (intent === "lunch") {
      const hour = localHour(new Date(event.starts_at), timezoneIdentifier)
      return hour >= 10 && hour < 16
    }
    if (intent === "breakfast") return localHour(new Date(event.starts_at), timezoneIdentifier) < 11
    if (intent === "dinner") return localHour(new Date(event.starts_at), timezoneIdentifier) >= 16
    if (intent === "wake") return /\b(wake|woke)\b/i.test(`${event.resident_summary} ${event.resident_detail ?? ""}`)
    if (intent === "activity" && question.toLocaleLowerCase("en-US").includes("garden")) {
      return `${event.resident_summary} ${event.resident_detail ?? ""} ${event.location ?? ""}`
        .toLocaleLowerCase("en-US")
        .includes("garden")
    }
    if (intent === "call" && callName) {
      return `${event.resident_summary} ${event.resident_detail ?? ""}`.toLocaleLowerCase("en-US")
        .includes(callName)
    }
    if (intent === "personLocation") {
      const subject = personLocationSubject(question)
      return !subject || `${event.resident_summary} ${event.resident_detail ?? ""}`
        .toLocaleLowerCase("en-US")
        .includes(subject)
    }
    return true
  })

  const checks: DecisionResult["checks"] = [{
    type: "candidate",
    result: candidates.length ? "passed" : "failed",
    detail: `${candidates.length} candidate event(s)`,
  }]
  if (!candidates.length) {
    return { intent, reason: "noMatchingFact", selectedEvent: null, matchedEventIDs: [], confirmation: null, checks }
  }

  const unexpired = candidates.filter((event) => new Date(event.valid_until) >= now)
  checks.push({
    type: "freshness",
    result: unexpired.length ? "passed" : "failed",
    detail: `${unexpired.length} current candidate(s)`,
  })
  if (!unexpired.length) {
    return { intent, reason: "expiredFact", selectedEvent: null, matchedEventIDs: candidates.map((event) => event.id), confirmation: null, checks }
  }

  const safeCandidates = unexpired.filter((event) =>
    event.state === "confirmed" &&
    event.resident_visible &&
    event.revoked_at === null &&
    event.cancelled_at === null
  )
  const currentConfirmations = confirmations.filter((confirmation) => confirmation.revoked_at === null)
  const verified = safeCandidates.flatMap((event) => {
    const confirmation = currentConfirmations.find((item) =>
      item.event_id === event.id && item.event_revision === event.revision
    )
    return confirmation ? [{ event, confirmation }] : []
  })
  checks.push({
    type: "confirmation",
    result: verified.length ? "passed" : "failed",
    detail: `${verified.length} verified candidate(s)`,
  })

  if (!verified.length) {
    return { intent, reason: "unconfirmedFact", selectedEvent: null, matchedEventIDs: unexpired.map((event) => event.id), confirmation: null, checks }
  }
  if (verified.length > 1) {
    checks.push({ type: "conflict", result: "failed", detail: "Multiple verified candidates" })
    return { intent, reason: "conflictingFacts", selectedEvent: null, matchedEventIDs: verified.map(({ event }) => event.id), confirmation: null, checks }
  }

  checks.push({ type: "conflict", result: "passed", detail: "One verified candidate" })
  return {
    intent,
    reason: "exactMatch",
    selectedEvent: verified[0].event,
    matchedEventIDs: [verified[0].event.id],
    confirmation: verified[0].confirmation,
    checks,
  }
}

export function callSubject(question: string): string | null {
  const normalized = question.toLocaleLowerCase("en-US")
    .replace(/[^a-z\s'-]/g, " ")
    .replace(/\b(when|what|time|did|has|have|me|my|the|a|an|call|called|today|yesterday)\b/g, " ")
    .replace(/\s+/g, " ")
    .trim()
  return normalized || null
}

export function personLocationSubject(question: string): string | null {
  const normalized = question.toLocaleLowerCase("en-US")
    .replace(/[^a-z\s'-]/g, " ")
    .replace(/\b(where|is|now|right|currently|the|a|an)\b/g, " ")
    .replace(/\s+/g, " ")
    .trim()
  return normalized || null
}
