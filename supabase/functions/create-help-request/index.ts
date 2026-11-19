import { withSupabase } from "npm:@supabase/server@1"
import { authenticatedUserID, resolveResidentID } from "../_shared/auth.ts"
import type { HelpRequestResponse } from "../_shared/contracts.ts"
import { errorResponse, jsonResponse, readJSON, RequestError } from "../_shared/http.ts"
import { dispatchHelpRequest } from "../_shared/help-delivery.ts"

type CreateHelpRequestBody = {
  idempotencyKey?: string
  questionSummary?: string
  priority?: "normal" | "urgent"
}

export default {
  fetch: withSupabase({ auth: "user" }, async (request, context) => {
    if (request.method !== "POST") {
      return errorResponse("method_not_allowed", "Use POST for this operation.", 405)
    }

    try {
      const body = await readJSON<CreateHelpRequestBody>(request)
      if (!body.idempotencyKey || !isUUID(body.idempotencyKey)) {
        throw new RequestError("invalid_idempotency_key", "A valid request identifier is required.", 400)
      }
      const summary = body.questionSummary?.trim() ?? ""
      if (!summary || summary.length > 500) {
        throw new RequestError("invalid_summary", "A short question summary is required.", 400)
      }

      const residentID = await resolveResidentID(
        context.supabaseAdmin,
        authenticatedUserID(context),
      )
      const { data: existing, error: existingError } = await context.supabaseAdmin
        .from("help_requests")
        .select("id, lifecycle, created_at, sent_at, acknowledged_at, failure_reason")
        .eq("resident_id", residentID)
        .eq("idempotency_key", body.idempotencyKey)
        .maybeSingle()
      if (existingError) throw existingError
      if (existing) {
        if (existing.lifecycle === "created" || existing.lifecycle === "failed") {
          const retryRecord = await deliveryRecord(context.supabaseAdmin, existing.id)
          await dispatchHelpRequest(context.supabaseAdmin, retryRecord)
        }
        return jsonResponse(await currentReceipt(context.supabaseAdmin, existing.id))
      }

      const { data: created, error: createError } = await context.supabaseAdmin
        .from("help_requests")
        .insert({
          resident_id: residentID,
          idempotency_key: body.idempotencyKey,
          question_summary: summary,
          priority: body.priority ?? "normal",
          lifecycle: "created",
        })
        .select("id, lifecycle, created_at, sent_at, acknowledged_at, failure_reason")
        .single()
      if (createError) throw createError

      await dispatchHelpRequest(
        context.supabaseAdmin,
        await deliveryRecord(context.supabaseAdmin, created.id),
      )
      return jsonResponse(await currentReceipt(context.supabaseAdmin, created.id), 201)
    } catch (error) {
      if (error instanceof RequestError) {
        return errorResponse(error.code, error.message, error.status)
      }
      console.error("create-help-request failed", error)
      return errorResponse("service_unavailable", "I couldn’t send the request yet.", 503)
    }
  }),
}

async function deliveryRecord(supabaseAdmin: any, requestID: string): Promise<any> {
  const { data, error } = await supabaseAdmin
    .from("help_requests")
    .select("id, resident_id, question_summary, priority, lifecycle")
    .eq("id", requestID)
    .single()
  if (error) throw error
  return data
}

async function currentReceipt(supabaseAdmin: any, requestID: string): Promise<HelpRequestResponse> {
  const { data, error } = await supabaseAdmin
    .from("help_requests")
    .select("id, lifecycle, created_at, sent_at, acknowledged_at, failure_reason")
    .eq("id", requestID)
    .single()
  if (error) throw error
  return receipt(data)
}

function isUUID(value: string): boolean {
  return /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value)
}

function receipt(record: any): HelpRequestResponse {
  return {
    requestID: record.id,
    lifecycle: record.lifecycle,
    createdAt: record.created_at,
    sentAt: record.sent_at,
    acknowledgedAt: record.acknowledged_at,
    failureMessage: record.failure_reason ? "The request could not be delivered yet." : null,
  }
}
