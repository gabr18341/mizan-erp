import { createServer } from "node:http";
import type { AddressInfo } from "node:net";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { z } from "zod";
import { formRoute } from "../form-route";
import { postForm } from "../post-form";
import { ok } from "../result";

// T009 review: a file sent on a line that hangs. The request must really end, and the next one must really leave.
describe("postForm, against a server that does not answer", () => {
  const seen: { url: string; closed: boolean }[] = [];
  const server = createServer((req, res) => {
    const me = { url: req.url!, closed: false };
    seen.push(me);
    res.on("close", () => { me.closed = !res.writableEnded; });
    req.resume();
    if (req.url === "/ok") res.end(JSON.stringify({ ok: true, data: 1, warnings: [] }));
    else if (req.url === "/no") { res.statusCode = 403; res.end(JSON.stringify({ ok: false, code: "INSUFFICIENT_PERMISSION" })); }
    else if (req.url === "/page") res.end("<html>");
    else if (req.url === "/other") res.end("{}");
  });
  let at = "";
  beforeAll(async () => { await new Promise<void>((r) => server.listen(0, "127.0.0.1", r)); at = `http://127.0.0.1:${(server.address() as AddressInfo).port}`; });
  afterAll(() => { server.closeAllConnections(); server.close(); });
  beforeEach(() => { seen.length = 0; });

  it("one that hangs is ended after its time, on the wire too, and the next leaves at once, even before that", async () => {
    const form = new FormData();
    form.set("file", new File(["x"], "file"));
    const hung = postForm(`${at}/hang`, form, 300);
    const lost = expect(hung).rejects.toThrow();
    await vi.waitFor(() => expect(seen).toHaveLength(1));
    await expect(postForm(`${at}/ok`, { a: "b" }, 1000)).resolves.toEqual({ ok: true, data: 1, warnings: [] });
    expect(seen.map((s) => s.closed)).toEqual([false, false]); // the first is still held
    await lost;
    await vi.waitFor(() => expect(seen[0].closed).toBe(true));
  });
  it("a refusal is an answer; a page or anything else that is not the route's is not", async () => {
    await expect(postForm(`${at}/no`, {}, 1000)).resolves.toEqual({ ok: false, code: "INSUFFICIENT_PERMISSION" });
    await expect(postForm(`${at}/page`, {}, 1000)).rejects.toThrow();
    await expect(postForm(`${at}/other`, {}, 1000)).rejects.toThrow("NO_ANSWER");
  });
});

describe("formRoute: the order of a server action, for this site's pages only", () => {
  const call = vi.fn(async (d: { id: string; file?: File }) => ok(d.id));
  const userId = vi.fn(async (): Promise<string | null> => "u");
  const go = (init: RequestInit & { headers?: Record<string, string> }) => formRoute(new Request("https://app.test/api/x", { method: "POST", ...init, headers: { origin: "https://app.test", host: "app.test", ...init.headers } }),
    { schema: z.object({ id: z.string().min(1), file: z.instanceof(File).optional() }), maxBytes: 1000, userId, call });
  const json = (o: object) => ({ body: JSON.stringify(o), headers: { "content-type": "application/json" } });
  beforeEach(() => vi.clearAllMocks());

  it("takes a form with a file, and an object", async () => {
    const form = new FormData();
    form.set("id", "1");
    form.set("file", new File(["x"], "file"));
    expect(await (await go({ body: form })).json()).toEqual({ ok: true, data: "1", warnings: [] });
    expect(call.mock.calls[0][0].file).toBeInstanceOf(File);
    expect((await go(json({ id: "2" }))).status).toBe(200);
  });
  it("another site, no origin at all: refused before anything is read", async () => {
    for (const headers of [{ origin: "https://evil.test" }, { origin: "null" }]) expect((await go({ ...json({ id: "1" }), headers: { "content-type": "application/json", ...headers } })).status).toBe(403);
    expect(userId).not.toHaveBeenCalled();
    expect((await go({ ...json({ id: "1" }), headers: { "content-type": "application/json", origin: "null", "sec-fetch-site": "same-origin" } })).status).toBe(200);
  });
  it("too large, not what it should be, no session: refused, the service not asked", async () => {
    expect(await (await go({ ...json({ id: "1" }), headers: { "content-length": "1001" } })).json()).toMatchObject({ code: "VALIDATION_FAILED", detail: { errors: [{ field: "file", code: "size" }] } });
    expect((await go(json({ id: "" }))).status).toBe(400);
    expect((await go({ body: "{", headers: { "content-type": "application/json" } })).status).toBe(400);
    userId.mockResolvedValueOnce(null);
    expect((await go(json({ id: "1" }))).status).toBe(401);
    expect(call).not.toHaveBeenCalled();
  });
});
