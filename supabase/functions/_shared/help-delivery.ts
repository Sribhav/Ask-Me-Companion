import {
  apnsConfiguration,
  invalidatesAPNsToken,
  isRetryableAPNsStatus,
  sendAPNsNotification,
} from "./apns.ts"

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
  retrying = false,
): Promise<void> {
  if (["acknowledged", "responding", "transferred", "closed"].includes(request.lifecycle)) return
  if (request.lifecycle === "sent" && !retrying) return

  const recipients = await ensureRecipients(supabaseAdmin, request)
  if (!recipients.length) {
    await enqueueFallback(supabaseAdmin, request, "no_eligible_caregiver")
    return
  }

  // The authenticated caregiver inbox is a successful delivery channel even
  // when an out-of-app provider is unavailable.
  await updateRequest(supabaseAdmin, request.id, {
    lifecycle: "sent",
    sent_at: new Date().toISOString(),
    failure_reason: null,
  })

  const apns = apnsConfiguration()
  const webhookURL = Deno.env.get("HELP_NOTIFICATION_WEBHOOK_URL")
  const webhookToken = Deno.env.get("HELP_NOTIFICATION_WEBHOOK_TOKEN")
  const hasWebhook = Boolean(webhookURL && webhookToken && isHTTPSURL(webhookURL))
  if (!apns && !hasWebhook) return

  let acceptedCount = 0

  for (const recipient of recipients) {
    const attemptNumber = await nextAttemptNumber(supabaseAdmin, recipient.id)
    if (attemptNumber > maximumAttempts) continue

    const endpoint = apns ? await notificationEndpoint(supabaseAdmin, recipient.person_id, apns.environment, apns.bundleID) : undefined
    if (apns && !endpoint && !hasWebhook) continue
    const provider = endpoint ? "apns" : "webhook"
    const { data: attempt, error: attemptError } = await supabaseAdmin
      .from("notification_attempts")
      .insert({
        help_request_id: request.id,
        help_recipient_id: recipient.id,
        provider,
        notification_endpoint_id: endpoint?.id,
        status: attemptNumber === 1 ? "pending" : "retrying",
        attempt_number: attemptNumber,
      })
      .select("id")
      .single()
    if (attemptError) throw attemptError

    try {
      const response = endpoint && apns
        ? await sendAPNsNotification(apns, endpoint.device_token, request.id, request.priority, fetcher)
        : await fetcher(webhookURL!, {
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
      if (!response.ok) {
        if (endpoint && invalidatesAPNsToken(response.status)) {
          await supabaseAdmin.from("notification_endpoints").update({
            enabled: false,
            revoked_at: new Date().toISOString(),
          }).eq("id", endpoint.id)
        }
        const providerError = new Error(`Provider returned HTTP ${response.status}.`) as Error & { retryable?: boolean }
        providerError.retryable = endpoint ? isRetryableAPNsStatus(response.status) : response.status >= 500 || response.status === 429
        throw providerError
      }

      const { error } = await supabaseAdmin.from("notification_attempts").update({
        status: "providerAccepted",
        provider_message_id: response.headers.get("apns-id") ?? response.headers.get("x-provider-message-id"),
      }).eq("id", attempt.id)
      if (error) throw error
      acceptedCount += 1
    } catch (error) {
      const retryable = Boolean((error as { retryable?: boolean }).retryable) || !(error instanceof Error && error.message.includes("HTTP 4"))
      const nextAttemptAt = retryable && attemptNumber < maximumAttempts
        ? new Date(Date.now() + (attemptNumber === 1 ? 60_000 : 300_000)).toISOString()
        : null
      const { error: updateError } = await supabaseAdmin.from("notification_attempts").update({
        status: nextAttemptAt ? "retrying" : "failed",
        failed_at: new Date().toISOString(),
        failure_code: "provider_rejected",
        failure_detail: safeFailureDetail(error),
        retryable: Boolean(nextAttemptAt),
        next_attempt_at: nextAttemptAt,
      }).eq("id", attempt.id)
      if (updateError) throw updateError
    }
  }

  if (acceptedCount === 0) {
    const attemptsExhausted = await allAttemptsExhausted(supabaseAdmin, request.id)
    if (attemptsExhausted) await enqueueFallback(supabaseAdmin, request, "retries_exhausted")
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
  const eligibleGrants = (grants ?? []).filter((grant: any) =>
    grant.access_role !== "resident_device" &&
    grant.capabilities?.includes("manage_help_requests") &&
    grant.accepted_at !== null &&
    grant.suspended_at === null &&
    (grant.expires_at === null || grant.expires_at > now)
  )
  // A person may temporarily have overlapping grants while being promoted
  // (for example caregiver -> administrator). Route to the person, not to
  // each grant, or a batched upsert will contain the same conflict key twice.
  const rolePriority: Record<string, number> = { family: 0, caregiver: 1, admin: 2 }
  const eligibleByUser = new Map<string, any>()
  for (const grant of eligibleGrants) {
    const existing = eligibleByUser.get(grant.user_id)
    if (!existing || (rolePriority[grant.access_role] ?? 0) > (rolePriority[existing.access_role] ?? 0)) {
      eligibleByUser.set(grant.user_id, grant)
    }
  }
  const eligible = [...eligibleByUser.values()]
  if (!eligible.length) return []

  const { data: availability, error: availabilityError } = await supabaseAdmin
    .from("caregiver_availability")
    .select("user_id, is_available, unavailable_until")
    .eq("resident_id", request.resident_id)
    .in("user_id", eligible.map((grant: any) => grant.user_id))
  if (availabilityError) throw availabilityError
  const unavailable = new Set((availability ?? [])
    .filter((entry: any) => !entry.is_available && (!entry.unavailable_until || entry.unavailable_until > now))
    .map((entry: any) => entry.user_id))
  const available = eligible.filter((grant: any) => !unavailable.has(grant.user_id))
  if (!available.length) return []

  const userIDs = available.map((grant: any) => grant.user_id)
  const { data: profiles, error: profileError } = await supabaseAdmin
    .from("user_profiles").select("user_id, display_name").in("user_id", userIDs)
  if (profileError) throw profileError
  const names = new Map((profiles ?? []).map((profile: any) => [profile.user_id, profile.display_name]))
  const rows = available.map((grant: any) => ({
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

async function updateRequest(supabaseAdmin: SupabaseAdmin, requestID: string, values: Record<string, unknown>) {
  const { error } = await supabaseAdmin.from("help_requests").update(values).eq("id", requestID)
  if (error) throw error
}

async function notificationEndpoint(
  supabaseAdmin: SupabaseAdmin,
  userID: string,
  environment: string,
  bundleID: string,
): Promise<{ id: string; device_token: string } | undefined> {
  const { data, error } = await supabaseAdmin.from("notification_endpoints")
    .select("id, device_token")
    .eq("user_id", userID)
    .eq("environment", environment)
    .eq("bundle_id", bundleID)
    .eq("enabled", true)
    .is("revoked_at", null)
    .order("last_seen_at", { ascending: false })
    .limit(1)
  if (error) throw error
  return data?.[0]
}

async function allAttemptsExhausted(supabaseAdmin: SupabaseAdmin, requestID: string): Promise<boolean> {
  const { data, error } = await supabaseAdmin.from("notification_attempts")
    .select("status, attempt_number")
    .eq("help_request_id", requestID)
  if (error) throw error
  return Boolean(data?.length) && data.every((attempt: any) =>
    attempt.status === "failed" && attempt.attempt_number >= maximumAttempts
  )
}

async function enqueueFallback(
  supabaseAdmin: SupabaseAdmin,
  request: HelpRequestRecord,
  reason: "no_eligible_caregiver" | "retries_exhausted" | "provider_unavailable",
) {
  const { error } = await supabaseAdmin.from("help_fallback_queue").upsert({
    help_request_id: request.id,
    resident_id: request.resident_id,
    reason,
    status: "queued",
    queued_at: new Date().toISOString(),
  }, { onConflict: "help_request_id" })
  if (error) throw error
  await updateRequest(supabaseAdmin, request.id, {
    lifecycle: "transferred",
    failure_reason: null,
  })
}

function isHTTPSURL(value: string): boolean {
  try { return new URL(value).protocol === "https:" } catch { return false }
}

function safeFailureDetail(error: unknown): string {
  return (error instanceof Error ? error.message : "Unknown provider failure.").slice(0, 500)
}
