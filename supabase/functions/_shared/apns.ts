export type APNsConfiguration = {
  keyID: string
  teamID: string
  bundleID: string
  privateKey: string
  environment: "sandbox" | "production"
}

let cachedToken: { value: string; createdAt: number } | undefined

export function apnsConfiguration(): APNsConfiguration | undefined {
  const keyID = Deno.env.get("APNS_KEY_ID")
  const teamID = Deno.env.get("APNS_TEAM_ID")
  const bundleID = Deno.env.get("APNS_BUNDLE_ID")
  const privateKey = Deno.env.get("APNS_PRIVATE_KEY")
  const environment = Deno.env.get("APNS_ENVIRONMENT")
  if (!keyID || !teamID || !bundleID || !privateKey) return undefined
  if (environment !== "sandbox" && environment !== "production") return undefined
  return { keyID, teamID, bundleID, privateKey, environment }
}

export async function sendAPNsNotification(
  configuration: APNsConfiguration,
  deviceToken: string,
  requestID: string,
  priority: "normal" | "urgent",
  fetcher: typeof fetch = fetch,
): Promise<Response> {
  const host = configuration.environment === "production"
    ? "https://api.push.apple.com"
    : "https://api.sandbox.push.apple.com"
  const authorization = await providerToken(configuration)
  return await fetcher(`${host}/3/device/${deviceToken}`, {
    method: "POST",
    headers: {
      "authorization": `bearer ${authorization}`,
      "apns-topic": configuration.bundleID,
      "apns-push-type": "alert",
      "apns-priority": priority === "urgent" ? "10" : "10",
      "content-type": "application/json",
    },
    body: JSON.stringify({
      aps: {
        alert: {
          title: "Care Team",
          body: "A resident needs your attention.",
        },
        sound: "default",
      },
      category: "resident_help_request",
      helpRequestID: requestID,
    }),
  })
}

export function isRetryableAPNsStatus(status: number): boolean {
  return status === 429 || status >= 500
}

export function invalidatesAPNsToken(status: number): boolean {
  return status === 400 || status === 410
}

async function providerToken(configuration: APNsConfiguration): Promise<string> {
  const now = Math.floor(Date.now() / 1000)
  if (cachedToken && now - cachedToken.createdAt < 50 * 60) return cachedToken.value

  const header = base64URL(JSON.stringify({ alg: "ES256", kid: configuration.keyID }))
  const claims = base64URL(JSON.stringify({ iss: configuration.teamID, iat: now }))
  const signingInput = `${header}.${claims}`
  const key = await crypto.subtle.importKey(
    "pkcs8",
    pemBytes(configuration.privateKey),
    { name: "ECDSA", namedCurve: "P-256" },
    false,
    ["sign"],
  )
  const signature = await crypto.subtle.sign(
    { name: "ECDSA", hash: "SHA-256" },
    key,
    new TextEncoder().encode(signingInput),
  )
  const value = `${signingInput}.${base64URLBytes(new Uint8Array(signature))}`
  cachedToken = { value, createdAt: now }
  return value
}

function pemBytes(value: string): ArrayBuffer {
  const normalized = value.replace(/\\n/g, "\n")
  const base64 = normalized
    .replace("-----BEGIN PRIVATE KEY-----", "")
    .replace("-----END PRIVATE KEY-----", "")
    .replace(/\s/g, "")
  return Uint8Array.from(atob(base64), (character) => character.charCodeAt(0)).buffer
}

function base64URL(value: string): string {
  return base64URLBytes(new TextEncoder().encode(value))
}

function base64URLBytes(value: Uint8Array): string {
  let binary = ""
  for (const byte of value) binary += String.fromCharCode(byte)
  return btoa(binary).replace(/=/g, "").replace(/\+/g, "-").replace(/\//g, "_")
}
