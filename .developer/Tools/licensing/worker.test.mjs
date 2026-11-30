import test from "node:test"
import assert from "node:assert/strict"
import {readFileSync} from "node:fs"
import {DatabaseSync} from "node:sqlite"
import {createHash, randomBytes} from "node:crypto"
import worker from "./worker.mjs"

test("first activation, contention, renewal and revocation", async () => {
    const db = new DatabaseSync(":memory:")
    db.exec(readFileSync(new URL("./schema.sql", import.meta.url), "utf8"))
    const env = {DB: {prepare(sql) { return {bind(...args) { return {
        run: () => ({meta: db.prepare(sql).run(...args)})
    }}}}}}
    const add = label => {
        const token = randomBytes(24).toString("hex")
        db.prepare("INSERT INTO licenses(label,digest) VALUES (?,?)").run(label, createHash("sha256").update(token).digest("hex"))
        return token
    }
    const verify = async (key, mac, machine) => (await worker.fetch(new Request("https://example.test/v1/verify", {
        method: "POST", headers: {Authorization: "Bearer " + key}, body: JSON.stringify({mac, machine})
    }), env)).status
    const a = add("one"), b = add("two")
    const first = "1".repeat(64), second = "2".repeat(64)
    const result = await Promise.all([verify(a, first, first), verify(a, second, second)])
    assert.deepEqual([...result].sort(), [204,403])
    const device = result[0] === 204 ? first : second
    const other = device === first ? second : first
    assert.equal(await verify(a, device, device), 204)
    assert.equal(await verify(b, device, other), 403)
    assert.equal(await verify(b, other, device), 403)
    db.prepare("DELETE FROM licenses WHERE label='one'").run()
    assert.equal(await verify(a, device, device), 403)
    assert.equal(await verify(b, device, device), 204)
    db.close()
})
