import { withSupabase } from "npm:@supabase/server@1"
import { authenticatedUserID, resolveResidentID } from "../_shared/auth.ts"
import type { ResidentAnswerResponse } from "../_shared/contracts.ts"
import {
  classifyQuestion,
  decideQuestion,
  type DecisionReason,
  type DecisionResult,
} from "../_shared/decision.ts"
import { errorResponse, jsonResponse, readJSON, RequestError } from "../_shared/http.ts"

type AskQuestionBody = { question?: string }
type CaregiverShift = {
  caregiver_display_name: string
  starts_at: string
  ends_at: string
}

export default {
  fetch: withSupabase({ auth: "user" }, async (request, context) => {
    if (request.method !== "POST") {
      return errorResponse("method_not_allowed", "Use POST for this operation.", 405)
    }

    try {
      const body = await readJSON<AskQuestionBody>(request)
      const question = body.question?.trim() ?? ""
      if (!question || question.length > 500) {
        throw new RequestError("invalid_question", "Please ask a short question.", 400)
      }

      const residentID = await resolveResidentID(
        context.supabaseAdmin,
        authenticatedUserID(context),
      )
      const now = new Date()
      const intent = classifyQuestion(question)
      const { data: resident, error: residentError } = await context.supabaseAdmin
        .from("residents")
        .select("timezone_identifier, location_summary")
        .eq("id", residentID)
        .single()
      if (residentError) throw residentError

      let decision: DecisionResult
      let shift: CaregiverShift | null = null
      if (intent === "caregiverCurrent" || intent === "caregiverNext") {
        let query = context.supabase
          .from("shifts")
          .select("caregiver_display_name, starts_at, ends_at")
          .eq("resident_id", residentID)

        query = intent === "caregiverCurrent"
          ? query.lte("starts_at", now.toISOString()).gt("ends_at", now.toISOString())
          : query.gt("starts_at", now.toISOString())

        const { data: shifts, error: shiftError } = await query
          .order("starts_at")
          .limit(1)
        if (shiftError) throw shiftError
        shift = shifts?.[0] ?? null
        decision = shiftDecision(intent, shift !== null)
      } else if (intent === "location") {
        decision = fixedDecision(intent, "exactMatch")
      } else if (intent === "today") {
        decision = fixedDecision(intent, "exactMatch")
      } else if (intent === "dateTime") {
        decision = fixedDecision(intent, "exactMatch")
      } else {
        const { data: events, error: eventError } = await context.supabaseAdmin
          .from("events")
          .select("id, event_type, starts_at, ends_at, timezone_identifier, resident_summary, resident_detail, location, state, valid_until, resident_visible, completed, actual_occurrence_at, completed_at, revision, revoked_at, cancelled_at")
          .eq("resident_id", residentID)
          .in("event_type", ["meal", "visit", "activity", "call", "medication", "appointment", "personalItem", "sleep", "dailyCare", "personLocation"])
          .order("starts_at")
        if (eventError) throw eventError

        const { data: confirmations, error: confirmationError } = await context.supabaseAdmin
          .from("confirmations")
          .select("event_id, event_revision, source_display_name, confirmed_at, revoked_at")
          .eq("resident_id", residentID)
        if (confirmationError) throw confirmationError

        decision = decideQuestion(
          intent,
          events ?? [],
          confirmations ?? [],
          now,
          resident.timezone_identifier,
          question,
        )
      }

      const presentation = intent === "caregiverCurrent" || intent === "caregiverNext"
        ? caregiverShiftPresentation(intent, shift, resident.timezone_identifier)
        : residentPresentation(
          decision,
          resident.location_summary,
          now,
          resident.timezone_identifier,
          question,
        )
      const decisionID = await persistDecision(
        context.supabaseAdmin,
        residentID,
        question,
        decision,
        presentation.message,
        now,
      )

      const response: ResidentAnswerResponse = {
        decisionID,
        outcome: decision.reason === "exactMatch" ? "confirmed" : "needsHuman",
        message: presentation.message,
        detail: presentation.detail,
        location: presentation.location,
        confirmationSource: decision.confirmation?.source_display_name ?? null,
        confirmedAt: decision.confirmation?.confirmed_at ?? null,
        dataAsOf: now.toISOString(),
        nextAction: decision.reason === "exactMatch" ? "none" : "askPerson",
      }
      return jsonResponse(response)
    } catch (error) {
      if (error instanceof RequestError) {
        return errorResponse(error.code, error.message, error.status)
      }
      console.error("ask-resident-question failed", error)
      return errorResponse("service_unavailable", "I can’t confirm that right now. I can ask someone for you.", 503)
    }
  }),
}

function fixedDecision(intent: "location" | "today" | "dateTime", reason: DecisionReason): DecisionResult {
  return {
    intent,
    reason,
    selectedEvent: null,
    matchedEventIDs: [],
    confirmation: null,
    checks: [{ type: "approvedData", result: "passed", detail: `${intent} uses resident-safe server data` }],
  }
}

function shiftDecision(
  intent: "caregiverCurrent" | "caregiverNext",
  visible: boolean,
): DecisionResult {
  return {
    intent,
    reason: visible ? "exactMatch" : "noMatchingFact",
    selectedEvent: null,
    matchedEventIDs: [],
    confirmation: null,
    checks: [{
      type: "shiftRowLevelSecurity",
      result: visible ? "passed" : "failed",
      detail: visible
        ? "The caller's database role may read this shift"
        : "No shift is visible to the caller's database role",
    }],
  }
}

function caregiverShiftPresentation(
  intent: "caregiverCurrent" | "caregiverNext",
  shift: CaregiverShift | null,
  timezoneIdentifier: string,
): { message: string; detail: string | null; location: string | null } {
  if (shift) {
    return {
      message: intent === "caregiverCurrent"
        ? `${shift.caregiver_display_name} is looking after you right now.`
        : `${shift.caregiver_display_name} is looking after you next.`,
      detail: `The shift is from ${formatTime(shift.starts_at, timezoneIdentifier)} to ${formatTime(shift.ends_at, timezoneIdentifier)}.`,
      location: null,
    }
  }
  return {
    message: intent === "caregiverNext"
      ? "I can’t access information about the next shift."
      : "I can’t confirm who is looking after you right now.",
    detail: "I can ask a caregiver to help.",
    location: null,
  }
}

function residentPresentation(
  decision: DecisionResult,
  locationSummary: string,
  now: Date,
  timezoneIdentifier: string,
  question: string,
): { message: string; detail: string | null; location: string | null } {
  if (decision.reason === "exactMatch") {
    if (decision.intent === "location") {
      return { message: locationSummary, detail: null, location: null }
    }
    if (decision.intent === "today") {
      return { message: "Here’s today so far.", detail: null, location: null }
    }
    if (decision.intent === "dateTime") {
      return {
        message: new Intl.DateTimeFormat("en-US", {
          timeZone: timezoneIdentifier,
          dateStyle: "full",
          timeStyle: "short",
        }).format(now),
        detail: null,
        location: null,
      }
    }
    if (decision.intent === "nextEvent") {
      const event = decision.selectedEvent!
      return {
        message: event.resident_summary,
        detail: `It starts at ${formatTime(event.starts_at, timezoneIdentifier)}${event.location ? ` in the ${event.location.toLocaleLowerCase("en-US")}` : ""}.`,
        location: event.location,
      }
    }
    const event = decision.selectedEvent!
    if (decision.intent === "breakfast" || decision.intent === "lunch" || decision.intent === "dinner") {
      const asksWhen = /\b(when|what\s+time)\b/i.test(question)
      const asksWhetherCompleted = /\b(did\s+i|have\s+i|when\s+did|already)\b/i.test(question)
      const asksForDetails = !asksWhen && /\b(what|menu|food|eat|serving|having)\b/i.test(question)
      const occurrenceTime = event.actual_occurrence_at ?? event.starts_at
      if (event.completed && (asksWhen || asksWhetherCompleted)) {
        return {
          message: `Yes, you had ${decision.intent} at ${formatTime(occurrenceTime, timezoneIdentifier)}${event.location ? ` in the ${event.location.toLocaleLowerCase("en-US")}` : ""}.`,
          detail: event.resident_detail,
          location: event.location,
        }
      }
      if (!event.completed && (asksWhen || asksWhetherCompleted)) {
        const prefix = asksWhetherCompleted && new Date(event.starts_at) <= now
          ? `I can’t confirm that you had ${decision.intent}. It was planned for`
          : `${capitalize(decision.intent)} is planned for`
        return {
          message: `${prefix} ${formatTime(event.starts_at, timezoneIdentifier)}${event.location ? ` in the ${event.location.toLocaleLowerCase("en-US")}` : ""}.`,
          detail: null,
          location: event.location,
        }
      }
      if (asksForDetails) {
        const hasSpecificMealDetail = event.resident_detail !== null
          && !/part of your regular/i.test(event.resident_detail)
        return {
          message: hasSpecificMealDetail
            ? event.resident_detail!
            : `I have the ${decision.intent} time, but no confirmed menu.`,
          detail: `${event.resident_summary}${event.location ? ` Location: ${event.location}.` : ""}`,
          location: event.location,
        }
      }
      return {
        message: event.completed
          ? `You had ${decision.intent} at ${formatTime(occurrenceTime, timezoneIdentifier)}.`
          : `${capitalize(decision.intent)} is planned for ${formatTime(event.starts_at, timezoneIdentifier)}.`,
        detail: event.resident_detail,
        location: event.location,
      }
    }
    if (decision.intent === "wake" || decision.intent === "call" || decision.intent === "medication") {
      const occurrenceTime = event.actual_occurrence_at ?? event.starts_at
      if (!event.completed && decision.intent === "call") {
        return {
          message: `A call is planned for ${formatTime(event.starts_at, timezoneIdentifier)}.`,
          detail: event.resident_summary,
          location: event.location,
        }
      }
      if (!event.completed && decision.intent === "medication") {
        return {
          message: `Your medicine is planned for ${formatTime(event.starts_at, timezoneIdentifier)}, but I don’t have a completed medication record yet.`,
          detail: "I can ask a caregiver to check.",
          location: event.location,
        }
      }
      if (event.completed && decision.intent === "call") {
        return {
          message: `The call happened at ${formatTime(occurrenceTime, timezoneIdentifier)}.`,
          detail: event.resident_detail ?? event.resident_summary,
          location: event.location,
        }
      }
      return {
        message: event.resident_summary,
        detail: event.resident_detail,
        location: event.location,
      }
    }
    if (decision.intent === "personalItem") {
      return {
        message: `The latest confirmed note says ${event.resident_summary} This was recorded at ${formatTime(event.starts_at, timezoneIdentifier)}, so it may have been moved.`,
        detail: event.resident_detail,
        location: event.location,
      }
    }
    if (decision.intent === "personLocation") {
      return {
        message: event.resident_summary,
        detail: event.resident_detail,
        location: event.location,
      }
    }
    if (["activity", "appointment", "dailyCare", "sleep", "visit"].includes(decision.intent)) {
      const occurrenceTime = event.actual_occurrence_at ?? event.starts_at
      const label = lifecycleLabel(decision.intent)
      return {
        message: event.completed
          ? `${label.completed} ${formatTime(occurrenceTime, timezoneIdentifier)}.`
          : `${label.planned} ${formatTime(event.starts_at, timezoneIdentifier)}.`,
        detail: event.resident_detail ?? event.resident_summary,
        location: event.location,
      }
    }
    return {
      message: event.resident_summary,
      detail: event.resident_detail,
      location: event.location,
    }
  }

  if (decision.reason === "clinicalQuestion") {
    if (decision.intent === "medicationUrgent") {
      return {
        message: "I can’t safely answer that.",
        detail: "I’ll help you get someone to check your medicine now.",
        location: null,
      }
    }
    return {
      message: "I can’t safely answer a health question, but I can ask a caregiver to help.",
      detail: null,
      location: null,
    }
  }
  if (decision.intent === "hydration") {
    return {
      message: "I’ll ask a caregiver to help you with a drink.",
      detail: "A caregiver can check what you need and whether there are any fluid instructions.",
      location: null,
    }
  }
  if (decision.intent === "nextEvent") {
    return {
      message: "I don’t have another confirmed event to show you right now.",
      detail: "I can ask someone to check what is planned next.",
      location: null,
    }
  }
  if (decision.intent === "dinner") {
    if (decision.reason === "noMatchingFact" || decision.reason === "expiredFact") {
      return {
        message: "You normally have dinner in the dining room, but I don’t have a confirmed dinner record for today.",
        detail: "I can ask someone to check.",
        location: "Dining room",
      }
    }
    return {
      message: "I can’t confirm that you had dinner yet.",
      detail: "I can ask someone to check.",
      location: null,
    }
  }
  if (decision.intent === "wake") {
    return {
      message: "Normally you wake up around 7:20 AM, but I can’t confirm today’s wake time.",
      detail: "I can ask someone to check and get back to you.",
      location: null,
    }
  }
  if (decision.intent === "call") {
    if (decision.reason === "conflictingFacts") {
      return {
        message: "I found more than one matching person.",
        detail: "Please say the person’s full name.",
        location: null,
      }
    }
    return {
      message: decision.reason === "noMatchingFact"
        ? "I don’t have a confirmed call from that person today."
        : "I can’t confirm when that person called.",
      detail: "Would you like me to ask someone?",
      location: null,
    }
  }
  if (decision.intent === "medication") {
    return {
      message: "I can’t safely answer that from the available medication record.",
      detail: "I’ll help you ask a caregiver to check now.",
      location: null,
    }
  }
  if (decision.intent === "appointment") {
    return {
      message: "I don’t have a confirmed appointment time.",
      detail: "I can ask someone to check.",
      location: null,
    }
  }
  if (decision.intent === "personalItem") {
    return {
      message: "I’m not sure where that item is.",
      detail: "I’ll ask someone to help look.",
      location: null,
    }
  }
  if (decision.intent === "sleep") {
    return {
      message: "I don’t have a confirmed sleep record for last night.",
      detail: "I can ask someone to check.",
      location: null,
    }
  }
  if (decision.intent === "dailyCare") {
    return {
      message: "I don’t have a confirmed care record for that.",
      detail: "I can ask a caregiver to check.",
      location: null,
    }
  }
  if (decision.intent === "personLocation") {
    return {
      message: "I’m not sure where that person is right now.",
      detail: "I can ask a caregiver to check.",
      location: null,
    }
  }
  return {
    message: "I can’t confirm that yet. I can ask someone for you.",
    detail: null,
    location: null,
  }
}

function formatTime(value: string, timezoneIdentifier: string): string {
  return new Intl.DateTimeFormat("en-US", {
    timeZone: timezoneIdentifier,
    hour: "numeric",
    minute: "2-digit",
  }).format(new Date(value))
}

function capitalize(value: string): string {
  return value.charAt(0).toLocaleUpperCase("en-US") + value.slice(1)
}

function lifecycleLabel(intent: string): { planned: string; completed: string } {
  switch (intent) {
    case "appointment": return { planned: "Your appointment is planned for", completed: "You attended your appointment at" }
    case "visit": return { planned: "The visit is planned for", completed: "The visit happened at" }
    case "dailyCare": return { planned: "Your care is planned for", completed: "Your care was completed at" }
    case "sleep": return { planned: "The sleep check is planned for", completed: "The sleep record was completed at" }
    default: return { planned: "The activity is planned for", completed: "You did the activity at" }
  }
}

async function persistDecision(
  supabaseAdmin: any,
  residentID: string,
  question: string,
  decision: DecisionResult,
  residentText: string,
  now: Date,
): Promise<string> {
  const { data: record, error } = await supabaseAdmin
    .from("answer_decisions")
    .insert({
      resident_id: residentID,
      question,
      normalized_intent: decision.intent,
      outcome: decision.reason === "exactMatch" ? "confirmed" : "needsHuman",
      selected_event_id: decision.selectedEvent?.id ?? null,
      resident_text: residentText,
      internal_reason: decision.reason,
      data_as_of: now.toISOString(),
    })
    .select("id")
    .single()
  if (error) throw error

  const checks = decision.checks.map((check, index) => ({
    decision_id: record.id,
    sequence: index + 1,
    verification_type: check.type,
    result: check.result,
    matched_record_ids: decision.matchedEventIDs,
    staff_detail: check.detail,
  }))
  if (checks.length) {
    const { error: checksError } = await supabaseAdmin.from("decision_checks").insert(checks)
    if (checksError) throw checksError
  }
  return record.id
}
