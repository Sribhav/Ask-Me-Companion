import assert from "node:assert/strict"
import test from "node:test"
import { resolveResidentID } from "../_shared/auth.ts"
import {
  isSafeConversationPlan,
  makeQueryPlan,
  parseConversationRequest,
} from "../_shared/conversation.ts"
import { errorResponse, jsonResponse, readJSON, RequestError } from "../_shared/http.ts"

const residentID = "10000000-0000-0000-0000-000000000001"

function queryClient(options: { grants?: unknown[]; devices?: unknown[]; error?: Error } = {}) {
  return {
    from(table: string) {
      const result = table === "resident_access"
        ? { data: options.grants ?? [], error: options.error ?? null }
        : { data: options.devices ?? [], error: options.error ?? null }
      const chain: Record<string, (...args: unknown[]) => unknown> = {}
      for (const method of ["select", "eq", "is"]) chain[method] = () => chain
      chain.limit = () => Promise.resolve(result)
      chain.then = (resolve: unknown) => Promise.resolve(result).then(resolve as never)
      return chain
    },
  }
}

test("Edge JSON helpers enforce content type and no-store responses", async () => {
  const request = new Request("https://edge.test", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ question: "When is lunch?" }),
  })
  assert.deepEqual(await readJSON(request), { question: "When is lunch?" })

  const response = jsonResponse({ ok: true })
  assert.equal(response.status, 200)
  assert.equal(response.headers.get("cache-control"), "no-store")
  assert.deepEqual(await response.json(), { ok: true })
})

test("Edge JSON helpers return stable safe error contracts", async () => {
  await assert.rejects(
    () => readJSON(new Request("https://edge.test", { method: "POST", body: "{}" })),
    (error: unknown) => error instanceof RequestError && error.status === 415,
  )
  const response = errorResponse("service_unavailable", "Please try again.", 503)
  assert.equal(response.status, 503)
  assert.deepEqual(await response.json(), {
    error: "service_unavailable",
    message: "Please try again.",
  })
})

test("resident authorization requires one active grant and registered device", async () => {
  await assert.rejects(
    () => resolveResidentID(queryClient(), undefined),
    (error: unknown) => error instanceof RequestError && error.status === 401,
  )
  await assert.rejects(
    () => resolveResidentID(queryClient(), "user-id"),
    (error: unknown) => error instanceof RequestError && error.status === 403,
  )
  await assert.rejects(
    () => resolveResidentID(queryClient({ grants: [{ resident_id: residentID, expires_at: null }] }), "user-id"),
    (error: unknown) => error instanceof RequestError && error.message.includes("not active"),
  )

  const resolved = await resolveResidentID(queryClient({
    grants: [{ resident_id: residentID, expires_at: null }],
    devices: [{ id: "device-id" }],
  }), "user-id")
  assert.equal(resolved, residentID)
})

test("conversation requests reject unknown fields and cap session context", () => {
  assert.throws(
    () => parseConversationRequest({ utterance: "hello", sql: "select * from residents" }),
    (error: unknown) => error instanceof RequestError && error.code === "invalid_conversation_request",
  )
  assert.throws(
    () => parseConversationRequest({
      utterance: "hello",
      recentTurns: Array.from({ length: 9 }, () => ({
        role: "resident",
        text: "hello",
        createdAt: new Date().toISOString(),
      })),
    }),
    (error: unknown) => error instanceof RequestError && error.code === "invalid_conversation_request",
  )
})

test("conversation plans allow only resident-safe intents and query fields", () => {
  const plan = {
    route: "informationRequest",
    intent: "meal",
    dateScope: "today",
    meal: "breakfast",
    personName: null,
    itemName: null,
    activityName: null,
    medicationPeriod: null,
    message: null,
    clarification: null,
  } as const
  assert.equal(isSafeConversationPlan(plan), true)
  assert.deepEqual(makeQueryPlan(plan), {
    version: 1,
    intent: "meal",
    dateScope: "today",
    meal: "breakfast",
    personName: null,
    itemName: null,
    activityName: null,
    medicationPeriod: null,
  })
  assert.equal(isSafeConversationPlan({ ...plan, intent: "sql" }), false)
})
