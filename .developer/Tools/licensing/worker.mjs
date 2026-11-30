const reply = status => new Response(null, {status, headers: {"Cache-Control": "no-store"}})

export default {
    async fetch(request, env) {
        if (new URL(request.url).pathname !== "/v1/verify") return reply(404)
        if (request.method !== "POST") return reply(405)
        const bearer = /^Bearer ([a-f0-9]{48})$/.exec(request.headers.get("Authorization") ?? "")
        if (!bearer) return reply(403)
        const body = await request.json().catch(() => null)
        const fingerprint = value => typeof value === "string" && /^[a-f0-9]{64}$/.test(value)
        if (!fingerprint(body?.mac) || !fingerprint(body?.machine)) return reply(400)
        const hash = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(bearer[1]))
        const digest = Array.from(new Uint8Array(hash), n => n.toString(16).padStart(2, "0")).join("")
        // One atomic write also checks continuing sessions against the authoritative database.
        const result = await env.DB.prepare(
            "UPDATE OR IGNORE licenses SET mac=?1, machine=?2 WHERE digest=?3 " +
            "AND (mac IS NULL OR (mac=?1 AND machine=?2))"
        ).bind(body.mac, body.machine, digest).run()
        return reply(result.meta.changes === 1 ? 204 : 403)
    }
}
