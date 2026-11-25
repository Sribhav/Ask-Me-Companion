import { withSupabase } from "npm:@supabase/server@1"
import { dispatchHelpRequest } from "../_shared/help-delivery.ts"
import { errorResponse, jsonResponse } from "../_shared/http.ts"

export default {
  fetch: withSupabase({ auth: "none" }, async (request, context) => {
    if (request.method !== "POST") {
      return errorResponse("method_not_allowed", "Use POST for this operation.", 405)
    }
    const cronSecret = Deno.env.get("HELP_RETRY_CRON_SECRET")
    if (!cronSecret || request.headers.get("authorization") !== `Bearer ${cronSecret}`) {
      return errorResponse("unauthorized", "A valid scheduler credential is required.", 401)
    }

    try {
      const now = new Date().toISOString()
      const { data: due, error } = await context.supabaseAdmin
        .from("notification_attempts")
        .select("help_request_id")
        .eq("status", "retrying")
        .eq("retryable", true)
        .lte("next_attempt_at", now)
        .limit(50)
      if (error) throw error

      const requestIDs = [...new Set((due ?? []).map((attempt: any) => attempt.help_request_id))]
      let processed = 0
      for (const requestID of requestIDs) {
        // Claim due rows before delivery. A second worker will no longer find
        // them in the retrying state.
        const { data: claimed, error: claimError } = await context.supabaseAdmin
          .from("notification_attempts")
          .update({ retryable: false, next_attempt_at: null })
          .eq("help_request_id", requestID)
          .eq("status", "retrying")
          .eq("retryable", true)
          .lte("next_attempt_at", now)
          .select("id")
        if (claimError) throw claimError
        if (!claimed?.length) continue

        const { data: helpRequest, error: requestError } = await context.supabaseAdmin
          .from("help_requests")
          .select("id, resident_id, question_summary, priority, lifecycle")
          .eq("id", requestID)
          .single()
        if (requestError) throw requestError
        await dispatchHelpRequest(context.supabaseAdmin, helpRequest, fetch, true)
        processed += 1
      }

      return jsonResponse({ processed })
    } catch (error) {
      console.error("retry-help-notifications failed", error)
      return errorResponse("retry_failed", "Notification retries could not be processed.", 503)
    }
  }),
}
