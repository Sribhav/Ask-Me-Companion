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
      if (intent === "location") {
        decision = fixedDecision(intent, "exactMatch")
      } else if (intent === "today") {
        decision = fixedDecision(intent, "exactMatch")
      } else {
        const { data: events, error: eventError } = await context.supabaseAdmin
          .from("events")
          .select("id, event_type, starts_at, ends_at, timezone_identifier, resident_summary, resident_detail, location, state, valid_until, resident_visible, completed, revision, revoked_at, cancelled_at")
          .eq("resident_id", residentID)
          .in("event_type", ["meal", "visit", "activity", "call", "medication"])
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

      const presentation = residentPresentation(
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

function fixedDecision(intent: "location" | "today", reason: DecisionReason): DecisionResult {
  return {
    intent,
    reason,
    selectedEvent: null,
    matchedEventIDs: [],
    confirmation: null,
    checks: [{ type: "approvedData", result: "passed", detail: `${intent} uses resident-safe server data` }],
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
    const event = decision.selectedEvent!
    if (decision.intent === "breakfast" || decision.intent === "lunch" || decision.intent === "dinner") {
      const asksWhen = /\b(when|what\s+time)\b/i.test(question)
      const asksForDetails = !asksWhen && /\b(what|menu|food|eat|serving|having)\b/i.test(question)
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
      if (asksWhen || decision.intent !== "dinner") {
        return {
          message: event.resident_summary,
          detail: event.location ? `It is planned in the ${event.location.toLocaleLowerCase("en-US")}.` : null,
          location: event.location,
        }
      }
    }
    if (decision.intent === "dinner") {
      if (!event.completed && new Date(event.starts_at) > now) {
        return {
          message: `Not yet. Dinner is planned for ${formatTime(event.starts_at, timezoneIdentifier)}${event.location ? ` in the ${event.location.toLocaleLowerCase("en-US")}` : ""}.`,
          detail: null,
          location: event.location,
        }
      }
      return {
        message: `Yes, you had dinner at ${formatTime(event.starts_at, timezoneIdentifier)}${event.location ? ` in the ${event.location.toLocaleLowerCase("en-US")}` : ""}.`,
        detail: event.resident_detail,
        location: event.location,
      }
    }
    if (decision.intent === "wake" || decision.intent === "call" || decision.intent === "medication") {
      return {
        message: event.resident_summary,
        detail: event.resident_detail,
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
