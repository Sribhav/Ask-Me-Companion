import assert from "node:assert/strict"
import test from "node:test"
import { dispatchHelpRequest } from "../_shared/help-delivery.ts"

type Result = { data?: unknown; error: Error | null }

function database(fixtures: Record<string, Result>) {
  const writes: Array<{ table: string; operation: string; value: unknown }> = []
  return {
    writes,
    client: {
      from(table: string) {
        let operation = "select"
        var value: unknown
        const chain: Record<string, (...args: any[]) => any> = {}
        chain.select = () => { operation = operation === "insert" ? "insert" : "select"; return chain }
        chain.eq = () => chain
        chain.is = () => chain
        chain.in = () => chain
        chain.order = () => chain
        chain.limit = () => chain
        chain.single = () => Promise.resolve(fixtures[`${table}:insert`] ?? fixtures[table] ?? { data: null, error: null })
        chain.insert = (input: unknown) => { operation = "insert"; value = input; writes.push({ table, operation, value }); return chain }
        chain.update = (input: unknown) => { operation = "update"; value = input; writes.push({ table, operation, value }); return chain }
        chain.upsert = (input: unknown) => { operation = "upsert"; value = input; writes.push({ table, operation, value }); return chain }
        chain.then = (resolve: (result: Result) => unknown) => Promise.resolve(fixtures[table] ?? { data: [], error: null }).then(resolve)
        return chain
      },
    },
  }
}

const request = {
  id: "request-1",
  resident_id: "resident-1",
  question_summary: "Please ask Erica to visit.",
  priority: "normal" as const,
  lifecycle: "routing",
}

test("no eligible caregiver routes the request to the staffed fallback queue", async () => {
  const db = database({
    help_recipients: { data: [], error: null },
    resident_access: { data: [], error: null },
  })

  await dispatchHelpRequest(db.client, request)

  const fallback = db.writes.find((write) => write.table === "help_fallback_queue")
  assert.ok(fallback)
  assert.equal((fallback.value as { reason: string }).reason, "no_eligible_caregiver")
})

test("provider outage records a bounded retry without undoing inbox delivery", async () => {
  const originalDeno = (globalThis as any).Deno
  ;(globalThis as any).Deno = {
    env: { get: (key: string) => ({
      HELP_NOTIFICATION_WEBHOOK_URL: "https://notifications.example.invalid",
      HELP_NOTIFICATION_WEBHOOK_TOKEN: "test-token",
    } as Record<string, string>)[key] },
  }
  const db = database({
    help_recipients: { data: [{ id: "recipient-1", person_id: "caregiver-1", display_name: "Erica" }], error: null },
    notification_attempts: { data: [], error: null },
    "notification_attempts:insert": { data: { id: "attempt-1" }, error: null },
  })

  try {
    await dispatchHelpRequest(
      db.client,
      request,
      async () => new Response(null, { status: 503 }),
    )
  } finally {
    ;(globalThis as any).Deno = originalDeno
  }

  const requestUpdate = db.writes.find((write) => write.table === "help_requests")
  assert.equal((requestUpdate?.value as { lifecycle: string }).lifecycle, "sent")
  const retry = db.writes.find((write) =>
    write.table === "notification_attempts" && write.operation === "update"
  )
  assert.equal((retry?.value as { status: string }).status, "retrying")
  assert.equal((retry?.value as { retryable: boolean }).retryable, true)
})
