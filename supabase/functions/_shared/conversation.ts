import { RequestError } from "./http.ts"

export const conversationRoutes = [
  "chat",
  "informationRequest",
  "clarificationRequired",
  "urgentEscalation",
  "unsupported",
] as const

export const conversationIntents = [
  "meal", "wakeTime", "call", "medication", "symptom", "hydration",
  "personLocation", "nextEvent", "visit", "appointment", "dailyCare",
  "sleep", "personalItem", "currentLocation", "dateTime", "todaySummary",
  "imageQuestion", "helpRequest",
] as const

export type ConversationRoute = typeof conversationRoutes[number]
export type ConversationIntent = typeof conversationIntents[number]
export type ConversationDateScope = "today" | "yesterday" | "tomorrow" | "recent" | "unspecified"

export type ConversationTurn = {
  role: "resident" | "companion"
  text: string
  createdAt: string
}

export type ConversationRequest = {
  version?: number
  sessionID?: string
  utterance?: string
  residentTimeZoneIdentifier?: string
  recentTurns?: ConversationTurn[]
}

export type ConversationPlan = {
  route: ConversationRoute
  intent: ConversationIntent | null
  dateScope: ConversationDateScope
  meal: string | null
  personName: string | null
  itemName: string | null
  activityName: string | null
  medicationPeriod: string | null
  message: string | null
  clarification: string | null
}

export function parseConversationRequest(value: unknown): Required<ConversationRequest> {
  if (!isRecord(value)) throw new RequestError("invalid_conversation_request", "The conversation request is invalid.", 400)
  const allowed = new Set(["version", "sessionID", "utterance", "residentTimeZoneIdentifier", "recentTurns"])
  if (Object.keys(value).some((key) => !allowed.has(key))) {
    throw new RequestError("invalid_conversation_request", "The conversation request contains unsupported fields.", 400)
  }

  if (value.version !== undefined && value.version !== 1) {
    throw new RequestError("unsupported_conversation_version", "This conversation version is not supported.", 400)
  }
  const utterance = typeof value.utterance === "string" ? value.utterance.trim() : ""
  if (!utterance || utterance.length > 500) {
    throw new RequestError("invalid_utterance", "Please say a little more.", 400)
  }
  if (value.sessionID !== undefined
    && (typeof value.sessionID !== "string" || !/^[0-9a-f-]{36}$/i.test(value.sessionID))) {
    throw new RequestError("invalid_conversation_request", "The conversation session is invalid.", 400)
  }
  const sessionID = value.sessionID ?? crypto.randomUUID()
  const timezone = typeof value.residentTimeZoneIdentifier === "string"
    ? value.residentTimeZoneIdentifier.slice(0, 100)
    : "UTC"
  const recentTurns = Array.isArray(value.recentTurns) ? value.recentTurns : []
  if (recentTurns.length > 8 || recentTurns.some((turn) => !isValidTurn(turn))) {
    throw new RequestError("invalid_conversation_request", "The conversation context is invalid.", 400)
  }

  return {
    version: typeof value.version === "number" ? value.version : 1,
    sessionID,
    utterance,
    residentTimeZoneIdentifier: timezone,
    recentTurns: recentTurns.slice(-8).map((turn) => ({
      role: turn.role,
      text: turn.text.slice(0, 500),
      createdAt: turn.createdAt,
    })),
  }
}

export function isSafeConversationPlan(value: unknown): value is ConversationPlan {
  if (!isRecord(value)) return false
  return conversationRoutes.includes(value.route as ConversationRoute)
    && (value.intent === null || conversationIntents.includes(value.intent as ConversationIntent))
    && ["today", "yesterday", "tomorrow", "recent", "unspecified"].includes(value.dateScope as string)
    && optionalString(value.meal)
    && optionalString(value.personName)
    && optionalString(value.itemName)
    && optionalString(value.activityName)
    && optionalString(value.medicationPeriod)
    && optionalString(value.message)
    && optionalString(value.clarification)
}

export function makeQueryPlan(plan: ConversationPlan) {
  return {
    version: 1,
    intent: plan.intent ?? "helpRequest",
    dateScope: plan.dateScope,
    meal: plan.meal,
    personName: plan.personName,
    itemName: plan.itemName,
    activityName: plan.activityName,
    medicationPeriod: plan.medicationPeriod,
  }
}

function isValidTurn(value: unknown): value is ConversationTurn {
  if (!isRecord(value)) return false
  return (value.role === "resident" || value.role === "companion")
    && typeof value.text === "string"
    && value.text.length <= 500
    && typeof value.createdAt === "string"
}

function optionalString(value: unknown): boolean {
  return value === null || (typeof value === "string" && value.length <= 500)
}

function isRecord(value: unknown): value is Record<string, any> {
  return typeof value === "object" && value !== null && !Array.isArray(value)
}
