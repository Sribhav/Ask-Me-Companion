import { RequestError } from "./http.ts"

type QueryClient = {
  from: (table: string) => any
}

export async function resolveResidentID(
  supabaseAdmin: QueryClient,
  userID: string | undefined,
): Promise<string> {
  if (!userID) {
    throw new RequestError("unauthorized", "A signed-in resident device is required.", 401)
  }

  const now = new Date().toISOString()
  const { data: grants, error: grantError } = await supabaseAdmin
    .from("resident_access")
    .select("resident_id, expires_at")
    .eq("user_id", userID)
    .eq("access_role", "resident_device")
    .eq("status", "active")
    .is("revoked_at", null)

  if (grantError) throw grantError
  const activeGrants = (grants ?? []).filter((grant: any) =>
    grant.expires_at === null || grant.expires_at > now
  )
  if (activeGrants.length !== 1) {
    throw new RequestError(
      "resident_access_denied",
      "This device is not assigned to an active resident.",
      403,
    )
  }

  const residentID = activeGrants[0].resident_id as string
  const { data: devices, error: deviceError } = await supabaseAdmin
    .from("registered_devices")
    .select("id")
    .eq("auth_user_id", userID)
    .eq("resident_id", residentID)
    .eq("status", "active")
    .is("revoked_at", null)
    .limit(1)

  if (deviceError) throw deviceError
  if (!devices?.length) {
    throw new RequestError(
      "device_not_registered",
      "This resident device is not active.",
      403,
    )
  }

  return residentID
}

export function authenticatedUserID(context: any): string | undefined {
  return context.userClaims?.id ?? context.jwtClaims?.sub
}
