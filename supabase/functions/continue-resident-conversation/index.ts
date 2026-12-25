import { withSupabase } from "npm:@supabase/server@1"
import { authenticatedUserID, resolveResidentID } from "../_shared/auth.ts"
import {
  isSafeConversationPlan,
  makeQueryPlan,
  parseConversationRequest,
  type ConversationPlan,
  type ConversationRequest,
  type ConversationTurn,
} from "../_shared/conversation.ts"
import { errorResponse, jsonResponse, readJSON, RequestError } from "../_shared/http.ts"

type ClassificationResult = {
  plan: ConversationPlan
  usedDeterministicFallback: boolean
}

const systemPrompt = `You are the routing layer for a care companion. Decide whether the resident is chatting
or asking for confirmed information. Breakfast is an example: "Breakfast was nice" is chat,
while "What did I have for breakfast?" is an information request.

Return only the requested JSON. Never answer factual questions yourself. Never invent resident facts.
For informationRequest, select one allowlisted intent and provide a typed query plan.
Use urgentEscalation for symptoms, falls, breathing trouble, chest pain, or emergencies.
Use clarificationRequired when the resident's request is too vague. Keep chat messages warm and brief.
The server, not you, owns authorization, resident identity, database access, and verified answers.`

export default {
  fetch: withSupabase({ auth: "user" }, async (request, context) => {
    if (request.method !== "POST") {
      return errorResponse("method_not_allowed", "Use POST for this operation.", 405)
    }

    try {
      const body = parseConversationRequest(await readJSON<ConversationRequest>(request))
      await resolveResidentID(context.supabaseAdmin, authenticatedUserID(context))
      const classification = await classifyWithLuna(body.utterance, body.recentTurns)
      const plan = classification.plan
      return jsonResponse({
        version: 1,
        sessionID: body.sessionID,
        route: plan.route,
        intent: plan.intent,
        queryPlan: plan.route === "informationRequest" || plan.route === "urgentEscalation"
          ? makeQueryPlan(plan)
          : null,
        message: plan.message,
        clarification: plan.clarification,
        residentAnswer: null,
        usedDeterministicFallback: classification.usedDeterministicFallback,
        createdAt: new Date().toISOString(),
      })
    } catch (error) {
      if (error instanceof RequestError) {
        return errorResponse(error.code, error.message, error.status)
      }
      console.error("continue-resident-conversation failed", error)
      return errorResponse("service_unavailable", "I can listen, but I can’t continue right now.", 503)
    }
  }),
}

async function classifyWithLuna(
  utterance: string,
  recentTurns: ConversationTurn[],
): Promise<ClassificationResult> {
  const apiKey = Deno.env.get("OPENAI_API_KEY")
  if (!apiKey) {
    return { plan: deterministicPlan(utterance), usedDeterministicFallback: true }
  }

  try {
    const response = await fetch("https://api.openai.com/v1/responses", {
    method: "POST",
    headers: {
      "authorization": `Bearer ${apiKey}`,
      "content-type": "application/json",
    },
    body: JSON.stringify({
      model: Deno.env.get("OPENAI_MODEL") || "gpt-6-luna",
      max_output_tokens: 300,
      input: [
        { role: "system", content: [{ type: "input_text", text: systemPrompt }] },
        { role: "user", content: [{ type: "input_text", text: JSON.stringify({ utterance, recentTurns }) }] },
      ],
      text: {
        format: {
          type: "json_schema",
          name: "conversation_route",
          strict: true,
          schema: {
            type: "object",
            additionalProperties: false,
            properties: {
              route: { type: "string", enum: ["chat", "informationRequest", "clarificationRequired", "urgentEscalation", "unsupported"] },
              intent: { type: ["string", "null"] },
              dateScope: { type: "string", enum: ["today", "yesterday", "tomorrow", "recent", "unspecified"] },
              meal: { type: ["string", "null"] },
              personName: { type: ["string", "null"] },
              itemName: { type: ["string", "null"] },
              activityName: { type: ["string", "null"] },
              medicationPeriod: { type: ["string", "null"] },
              message: { type: ["string", "null"] },
              clarification: { type: ["string", "null"] },
            },
            required: ["route", "intent", "dateScope", "meal", "personName", "itemName", "activityName", "medicationPeriod", "message", "clarification"],
          },
        },
      },
    }),
    })
    if (!response.ok) throw new Error(`OpenAI routing failed with status ${response.status}`)

    const payload = await response.json()
    const text = typeof payload.output_text === "string" ? payload.output_text : extractOutputText(payload)
    if (!text) throw new Error("OpenAI routing returned no structured output")
    const parsed = JSON.parse(text) as ConversationPlan
    if (!isSafeConversationPlan(parsed)) throw new Error("OpenAI routing returned an invalid plan")
    return { plan: parsed, usedDeterministicFallback: false }
  } catch (error) {
    console.error("Luna conversation routing failed; using deterministic fallback", error)
    return { plan: deterministicPlan(utterance), usedDeterministicFallback: true }
  }
}

function extractOutputText(payload: any): string | null {
  for (const item of payload.output ?? []) {
    for (const content of item.content ?? []) {
      if (typeof content.text === "string") return content.text
    }
  }
  return null
}

function deterministicPlan(utterance: string): ConversationPlan {
  const normalized = utterance.toLowerCase()
  const urgent = ["dizzy", "pain", "hurt", "fell", "fall", "chest", "breathing", "emergency"].some((term) => normalized.includes(term))
  if (urgent) {
    return basePlan("urgentEscalation", "symptom", "I’ll help you get someone’s attention.")
  }
  if (["what", "when", "where", "who", "did i", "have i", "is my", "what's next"].some((term) => normalized.includes(term))) {
    const intent = normalized.includes("breakfast") || normalized.includes("lunch") || normalized.includes("dinner")
      ? "meal"
      : normalized.includes("next")
        ? "nextEvent"
        : normalized.includes("today") || normalized.includes("my day")
          ? "todaySummary"
          : "helpRequest"
    return basePlan("informationRequest", intent, null)
  }
  return basePlan("chat", null, "I’m here with you. Tell me what’s on your mind.")
}

function basePlan(route: ConversationPlan["route"], intent: string | null, message: string | null): ConversationPlan {
  return {
    route,
    intent,
    dateScope: "unspecified",
    meal: null,
    personName: null,
    itemName: null,
    activityName: null,
    medicationPeriod: null,
    message,
    clarification: null,
  }
}
