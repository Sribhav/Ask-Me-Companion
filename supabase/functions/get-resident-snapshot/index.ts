import { withSupabase } from "npm:@supabase/server@1"
import { authenticatedUserID, resolveResidentID } from "../_shared/auth.ts"
import type { ResidentSnapshotResponse } from "../_shared/contracts.ts"
import { localDateKey } from "../_shared/decision.ts"
import { errorResponse, jsonResponse, RequestError } from "../_shared/http.ts"

export default {
  fetch: withSupabase({ auth: "user" }, async (request, context) => {
    if (request.method !== "GET" && request.method !== "POST") {
      return errorResponse("method_not_allowed", "Use GET or POST for this operation.", 405)
    }

    try {
      const residentID = await resolveResidentID(
        context.supabaseAdmin,
        authenticatedUserID(context),
      )
      const { data: resident, error: residentError } = await context.supabase
        .from("residents")
        .select("id, display_name, timezone_identifier, location_summary")
        .eq("id", residentID)
        .single()
      if (residentError) throw residentError

      const { data: events, error: eventError } = await context.supabase
        .from("resident_visible_events")
        .select("id, event_type, starts_at, ends_at, resident_summary, resident_detail, location, confirmation_source, confirmed_at, completed")
        .eq("resident_id", residentID)
        .order("starts_at")
      if (eventError) throw eventError

      const now = new Date()
      const today = (events ?? [])
        .filter((event) =>
          localDateKey(new Date(event.starts_at), resident.timezone_identifier) ===
            localDateKey(now, resident.timezone_identifier)
        )
        .map((event) => ({
          id: event.id,
          eventType: event.event_type,
          startsAt: event.starts_at,
          endsAt: event.ends_at,
          summary: event.resident_summary,
          detail: event.resident_detail,
          location: event.location,
          confirmationSource: event.confirmation_source,
          confirmedAt: event.confirmed_at,
          completed: event.completed,
        }))

      const response: ResidentSnapshotResponse = {
        residentID,
        displayName: resident.display_name,
        locationSummary: resident.location_summary,
        localDate: localDateKey(now, resident.timezone_identifier),
        timezoneIdentifier: resident.timezone_identifier,
        dataAsOf: now.toISOString(),
        prompts: ["When was breakfast?", "What have I done today?", "When is Beth coming?"],
        today,
      }
      return jsonResponse(response)
    } catch (error) {
      if (error instanceof RequestError) {
        return errorResponse(error.code, error.message, error.status)
      }
      console.error("get-resident-snapshot failed", error)
      return errorResponse("service_unavailable", "I couldn’t update your day right now.", 503)
    }
  }),
}
