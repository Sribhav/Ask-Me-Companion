import { withSupabase } from "npm:@supabase/server@1"
import { authenticatedUserID } from "../_shared/auth.ts"
import { errorResponse, jsonResponse, readJSON, RequestError } from "../_shared/http.ts"

type UploadBody = { eventID?: string; imageBase64?: string; mimeType?: string }

const extensions: Record<string, string> = {
  "image/jpeg": "jpg", "image/png": "png", "image/heic": "heic", "image/heif": "heif",
}

export default {
  fetch: withSupabase({ auth: "user" }, async (request, context) => {
    if (request.method !== "POST") return errorResponse("method_not_allowed", "Use POST.", 405)
    try {
      const userID = authenticatedUserID(context)
      if (!userID) throw new RequestError("unauthorized", "Sign in is required.", 401)
      const body = await readJSON<UploadBody>(request)
      const extension = body.mimeType ? extensions[body.mimeType] : undefined
      if (!body.eventID || !body.imageBase64 || !extension) {
        throw new RequestError("invalid_photo", "A supported event photo is required.", 400)
      }
      const bytes = Uint8Array.from(atob(body.imageBase64), (character) => character.charCodeAt(0))
      if (bytes.length === 0 || bytes.length > 5_242_880) {
        throw new RequestError("invalid_photo_size", "The photo must be 5 MB or smaller.", 400)
      }

      const { data: event, error: eventError } = await context.supabaseAdmin
        .from("events").select("id,resident_id,resident_summary").eq("id", body.eventID).single()
      if (eventError || !event) throw new RequestError("event_not_found", "The event is unavailable.", 404)

      const now = new Date().toISOString()
      const { data: grants, error: grantError } = await context.supabaseAdmin
        .from("resident_access").select("capabilities,expires_at")
        .eq("user_id", userID).eq("resident_id", event.resident_id).eq("status", "active")
        .not("accepted_at", "is", null).is("suspended_at", null).is("revoked_at", null)
      if (grantError) throw grantError
      const authorized = (grants ?? []).some((grant: any) =>
        (!grant.expires_at || grant.expires_at > now) &&
        (grant.capabilities.includes("prepare_drafts") || grant.capabilities.includes("confirm_information"))
      )
      if (!authorized) throw new RequestError("access_denied", "Photo upload is not authorized.", 403)

      const { data: profile } = await context.supabaseAdmin
        .from("user_profiles").select("display_name").eq("user_id", userID).maybeSingle()

      const { data: consent, error: consentError } = await context.supabaseAdmin
        .from("consent_records").select("id,expires_at").eq("resident_id", event.resident_id)
        .eq("consent_type", "photo").eq("status", "granted").is("revoked_at", null)
        .order("recorded_at", { ascending: false }).limit(1).maybeSingle()
      if (consentError) throw consentError
      if (!consent || (consent.expires_at && consent.expires_at <= now)) {
        throw new RequestError("photo_consent_required", "Active photo consent is required.", 403)
      }

      const path = `${event.resident_id}/${event.id}/${crypto.randomUUID()}.${extension}`
      const { error: uploadError } = await context.supabaseAdmin.storage
        .from("event-photos").upload(path, bytes, { contentType: body.mimeType, upsert: false })
      if (uploadError) throw uploadError

      const { data: authorization, error: authorizationError } = await context.supabaseAdmin
        .from("media_authorizations").insert({
          resident_id: event.resident_id, event_id: event.id, consent_record_id: consent.id,
          storage_object_path: path, purpose: "event-photo", resident_visible: true,
        }).select("id,storage_object_path").single()
      if (authorizationError) {
        await context.supabaseAdmin.storage.from("event-photos").remove([path])
        throw authorizationError
      }
      await context.supabaseAdmin.from("audit_entries").insert({
        resident_id: event.resident_id, actor_id: userID,
        actor_display_name: profile?.display_name ?? "Authorized caregiver",
        action: "Uploaded event photo", summary: event.resident_summary,
        metadata: { event_id: event.id, media_authorization_id: authorization.id },
      })
      return jsonResponse({ authorizationID: authorization.id, storagePath: authorization.storage_object_path }, 201)
    } catch (error) {
      if (error instanceof RequestError) return errorResponse(error.code, error.message, error.status)
      console.error("upload-event-photo failed", error)
      return errorResponse("service_unavailable", "The photo could not be uploaded.", 503)
    }
  }),
}
