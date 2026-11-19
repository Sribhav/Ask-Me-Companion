type SupabaseAdmin = { from: (table: string) => any }

type HelpRequestRecord = {
  id: string
  resident_id: string
  question_summary: string
  priority: "normal" | "urgent"
  lifecycle: string
}

type Recipient = { id: string; person_id: string; display_name: string }
const maximumAttempts = 3

export async function dispatchHelpRequest(
  supabaseAdmin: SupabaseAdmin,
  request: HelpRequestRecord,
  fetcher: typeof fetch = fetch,
): Promise<void> {
  if (["sent", "acknowledged", "responding", "transferred", "closed"].includes(request.lifecycle)) return

  const recipients = await ensureRecipients(supabaseAdmin, request)
  if (!recipients.length) {
    await markRequestFailed(supabaseAdmin, request.id, "No authorized caregiver is available.")
    return
  }

  const webhookURL = Deno.env.get("HELP_NOTIFICATION_WEBHOOK_URL")
  const webhookToken = Deno.env.get("HELP_NOTIFICATION_WEBHOOK_TOKEN")
  if (!webhookURL || !webhookToken || !isHTTPSURL(webhookURL)) {
    await markRequestFailed(supabaseAdmin, request.id, "Notification delivery is not configured.")
    return
  }

  await updateRequest(supabaseAdmin, request.id, { lifecycle: "routing", failure_reason: null })
  let acceptedCount = 0

  for (const recipient of recipients) {
    const attemptNumber = await nextAttemptNumber(supabaseAdmin, recipient.id)
    if (attemptNumber > maximumAttempts) continue

    const { data: attempt, error: attemptError } = await supabaseAdmin
      .from("notification_attempts")
      .insert({
        help_request_id: request.id,
        help_recipient_id: recipient.id,
        provider: "webhook",
        status: attemptNumber === 1 ? "pending" : "retrying",
        attempt_number: attemptNumber,
      })
      .select("id")
      .single()
    if (attemptError) throw attemptError

    try {
      const response = await fetcher(webhookURL, {
        method: "POST",
        headers: {
          "authorization": `Bearer ${webhookToken}`,
          "content-type": "application/json",
          "idempotency-key": `${request.id}:${recipient.id}:${attemptNumber}`,
        },
        body: JSON.stringify({
          helpRequestID: request.id,
          residentID: request.resident_id,
          recipientUserID: recipient.person_id,
          recipientDisplayName: recipient.display_name,
          questionSummary: request.question_summary,
          priority: request.priority,
        }),
      })
      if (!response.ok) throw new Error(`Provider returned HTTP ${response.status}.`)

      const { error } = await supabaseAdmin.from("notification_attempts").update({
        status: "providerAccepted",
        provider_message_id: response.headers.get("x-provider-message-id"),
      }).eq("id", attempt.id)
      if (error) throw error
      acceptedCount += 1
    } catch (error) {
      const { error: updateError } = await supabaseAdmin.from("notification_attempts").update({
        status: "failed",
        failed_at: new Date().toISOString(),
        failure_code: "provider_rejected",
        failure_detail: safeFailureDetail(error),
      }).eq("id", attempt.id)
      if (updateError) throw updateError
    }
  }

  if (acceptedCount > 0) {
    await updateRequest(supabaseAdmin, request.id, {
      lifecycle: "sent",
      sent_at: new Date().toISOString(),
      failure_reason: null,
    })
  } else {
    await markRequestFailed(supabaseAdmin, request.id, "The notification provider did not accept the request.")
  }
}

async function ensureRecipients(supabaseAdmin: SupabaseAdmin, request: HelpRequestRecord): Promise<Recipient[]> {
  const { data: existing, error: existingError } = await supabaseAdmin
    .from("help_recipients")
    .select("id, person_id, display_name")
    .eq("help_request_id", request.id)
    .eq("authorized", true)
    .in("assignment_status", ["candidate", "assigned"])
  if (existingError) throw existingError
  if (existing?.length) return existing as Recipient[]

  const now = new Date().toISOString()
  const { data: grants, error: grantError } = await supabaseAdmin
    .from("resident_access")
    .select("user_id, access_role, capabilities, accepted_at, suspended_at, expires_at")
    .eq("resident_id", request.resident_id)
    .eq("status", "active")
    .is("revoked_at", null)
  if (grantError) throw grantError
  const eligible = (grants ?? []).filter((grant: any) =>
    grant.access_role !== "resident_device" &&
    grant.capabilities?.includes("manage_help_requests") &&
    grant.accepted_at !== null &&
    grant.suspended_at === null &&
    (grant.expires_at === null || grant.expires_at > now)
  )
  if (!eligible.length) return []

  const userIDs = eligible.map((grant: any) => grant.user_id)
  const { data: profiles, error: profileError } = await supabaseAdmin
    .from("user_profiles").select("user_id, display_name").in("user_id", userIDs)
  if (profileError) throw profileError
  const names = new Map((profiles ?? []).map((profile: any) => [profile.user_id, profile.display_name]))
  const rows = eligible.map((grant: any) => ({
    help_request_id: request.id,
    person_id: grant.user_id,
    display_name: names.get(grant.user_id) ?? "Authorized caregiver",
    role: grant.access_role,
    authorized: true,
    assignment_status: "assigned",
    assigned_at: new Date().toISOString(),
  }))
  const { data: inserted, error: insertError } = await supabaseAdmin
    .from("help_recipients")
    .upsert(rows, { onConflict: "help_request_id,person_id" })
    .select("id, person_id, display_name")
  if (insertError) throw insertError
  return inserted as Recipient[]
}

async function nextAttemptNumber(supabaseAdmin: SupabaseAdmin, recipientID: string): Promise<number> {
  const { data, error } = await supabaseAdmin.from("notification_attempts")
    .select("attempt_number").eq("help_recipient_id", recipientID)
    .order("attempt_number", { ascending: false }).limit(1)
  if (error) throw error
  return (data?.[0]?.attempt_number ?? 0) + 1
}

async function markRequestFailed(supabaseAdmin: SupabaseAdmin, requestID: string, reason: string) {
  await updateRequest(supabaseAdmin, requestID, { lifecycle: "failed", failure_reason: reason })
}

async function updateRequest(supabaseAdmin: SupabaseAdmin, requestID: string, values: Record<string, unknown>) {
  const { error } = await supabaseAdmin.from("help_requests").update(values).eq("id", requestID)
  if (error) throw error
}

function isHTTPSURL(value: string): boolean {
  try { return new URL(value).protocol === "https:" } catch { return false }
}

function safeFailureDetail(error: unknown): string {
  return (error instanceof Error ? error.message : "Unknown provider failure.").slice(0, 500)
}
