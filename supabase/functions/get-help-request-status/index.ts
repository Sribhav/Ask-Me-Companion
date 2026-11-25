import { withSupabase } from "npm:@supabase/server@1"
import { authenticatedUserID, resolveResidentID } from "../_shared/auth.ts"
import type { HelpRequestResponse } from "../_shared/contracts.ts"
import { errorResponse, jsonResponse, readJSON, RequestError } from "../_shared/http.ts"
import { dispatchHelpRequest } from "../_shared/help-delivery.ts"

type HelpRequestStatusBody = { requestID?: string }

export default {
  fetch: withSupabase({ auth: "user" }, async (request, context) => {
    if (request.method !== "POST") {
      return errorResponse("method_not_allowed", "Use POST for this operation.", 405)
    }

    try {
      const body = await readJSON<HelpRequestStatusBody>(request)
      if (!body.requestID) {
        throw new RequestError("missing_request_id", "A help request identifier is required.", 400)
      }
      const residentID = await resolveResidentID(
        context.supabaseAdmin,
        authenticatedUserID(context),
      )
      const { data: record, error } = await context.supabaseAdmin
        .from("help_requests")
        .select("id, lifecycle, created_at, sent_at, acknowledged_at, staff_response, failure_reason")
        .eq("id", body.requestID)
        .eq("resident_id", residentID)
        .maybeSingle()
      if (error) throw error
      if (!record) {
        throw new RequestError("request_not_found", "That help request is not available.", 404)
      }

      if (record.lifecycle === "created" || record.lifecycle === "failed") {
        const { data: deliveryRecord, error: deliveryError } = await context.supabaseAdmin
          .from("help_requests")
          .select("id, resident_id, question_summary, priority, lifecycle")
          .eq("id", record.id)
          .single()
        if (deliveryError) throw deliveryError
        await dispatchHelpRequest(context.supabaseAdmin, deliveryRecord)

        const { data: refreshed, error: refreshError } = await context.supabaseAdmin
          .from("help_requests")
          .select("id, lifecycle, created_at, sent_at, acknowledged_at, staff_response, failure_reason")
          .eq("id", record.id)
          .single()
        if (refreshError) throw refreshError
        Object.assign(record, refreshed)
      }

      const response: HelpRequestResponse = {
        requestID: record.id,
        lifecycle: record.lifecycle,
        createdAt: record.created_at,
        sentAt: record.sent_at,
        acknowledgedAt: record.acknowledged_at,
        staffResponse: record.staff_response,
        failureMessage: record.failure_reason ? "The request could not be delivered yet." : null,
      }
      return jsonResponse(response)
    } catch (error) {
      if (error instanceof RequestError) {
        return errorResponse(error.code, error.message, error.status)
      }
      console.error("get-help-request-status failed", error)
      return errorResponse("service_unavailable", "I couldn’t update the request right now.", 503)
    }
  }),
}
