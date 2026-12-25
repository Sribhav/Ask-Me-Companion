import type { VoiceSafeError } from "./contracts.ts"

const jsonHeaders = {
  "content-type": "application/json; charset=utf-8",
  "cache-control": "no-store",
}

export function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: jsonHeaders })
}

export function errorResponse(
  error: string,
  message: string,
  status: number,
): Response {
  const body: VoiceSafeError = { error, message }
  return jsonResponse(body, status)
}

export async function readJSON<T>(request: Request): Promise<T> {
  const contentType = request.headers.get("content-type") ?? ""
  if (!contentType.includes("application/json")) {
    throw new RequestError("content_type", "A JSON request body is required.", 415)
  }

  try {
    return await request.json() as T
  } catch {
    throw new RequestError("invalid_json", "The request body is not valid JSON.", 400)
  }
}

export class RequestError extends Error {
  readonly code: string
  readonly status: number

  constructor(
    code: string,
    message: string,
    status: number,
  ) {
    super(message)
    this.code = code
    this.status = status
  }
}
