import { beforeEach, describe, expect, it, vi } from "vitest";
import { closedAnswer, closedExit, closedHref, closedLogin, isAuthCookie, isClosed, PATH_HEADER, saysClosed, whereFrom } from "../closed-session";
import { fail, toActionError } from "../result";

const api = (body: unknown, status = 401, headers: Record<string, string> = {}) => new Response(body === null ? null : typeof body === "string" ? body : JSON.stringify(body), { status, headers });

describe("«your session was closed», as the data API says it", () => {
  it("only the request hook's own refusal: not a token that ran out, a wrong key, a missing right, or a door's own words", async () => {
    expect(await saysClosed(api({ code: "PT401", message: "NOT_AUTHENTICATED" }))).toBe(true);
    for (const r of [api({ code: "PGRST303", message: "JWT expired" }), api({ message: "Invalid API key" }), api({ code: "42501" }), api("<html>"), api({ code: "PT401" }, 400), api({ code: "P0001", message: "NOT_AUTHENTICATED" }, 400)]) {
      expect(await saysClosed(r)).toBe(false);
    }
  });
  it("a count asked with HEAD has no body: the headers say", async () => {
    expect(await saysClosed(api(null, 401, { "proxy-status": "PostgREST; error=PT401" }))).toBe(true);
    expect(await saysClosed(api(null, 401, { "www-authenticate": 'Bearer error="invalid_token", error_description="JWT expired"' }))).toBe(false);
  });
  it("every repository reads it alike; a page leaves, an action and a route handler answer", async () => {
    const error = async (where: "page" | "action" | "api") => (await closedAnswer(where, "/c1/sales?q=1").json()) as { message: string; details: string };
    const page = await error("page");
    expect(closedExit(page)).toBe("/auth/closed?next=%2Fc1%2Fsales%3Fq%3D1");
    expect(closedExit(await error("action"))).toBeNull();
    expect(closedExit(await error("api"))).toBeNull();
    const mapped = toActionError({ ...page, code: "PT401", status: 401 });
    expect(mapped.code).toBe("NOT_AUTHENTICATED");
    expect(isClosed(fail(mapped.code, mapped.detail))).toBe(true);
    for (const r of [fail("NOT_AUTHENTICATED"), fail("NOT_AUTHENTICATED", { reason: "email_not_confirmed" }), null, undefined, { details: "x" }, { details: "null" }]) expect(isClosed(r as never)).toBe(false);
  });
  it("who asks", () => {
    const h = (o: Record<string, string>) => new Headers(o);
    expect(whereFrom(h({ "next-action": "x", [PATH_HEADER]: "/c1" }))).toBe("action");
    expect(whereFrom(h({ [PATH_HEADER]: "/api/alerts/counts" }))).toBe("api");
    expect(whereFrom(h({ [PATH_HEADER]: "/auth/closed" }))).toBe("api");
    expect(whereFrom(h({ [PATH_HEADER]: "/c1/sales" }))).toBe("page");
  });
  it("the ways out stay in this site", () => {
    expect([closedHref("/"), closedHref("https://evil.example"), closedHref("//evil.example")]).toEqual(["/auth/closed", "/auth/closed", "/auth/closed"]);
    expect([closedLogin("/"), closedLogin("/c1")]).toEqual(["/login?closed=1", "/login?closed=1&next=%2Fc1"]);
    expect(["sb-abc-auth-token", "sb-127-auth-token.1", "sb-abc-auth-token-code-verifier", "mizan_locale"].map(isAuthCookie)).toEqual([true, true, false, false]);
  });
});

const jar = vi.hoisted(() => ({ set: [] as [string, string][], headers: new Headers(), sealed: false, fetcher: null as null | typeof fetch }));
vi.mock("server-only", () => ({}));
vi.mock("next/server", () => ({ connection: async () => undefined }));
vi.mock("next/headers", () => ({ headers: async () => jar.headers, cookies: async () => ({ getAll: () => [], set: (n: string, v: string) => { if (jar.sealed) throw new Error("ReadonlyRequestCookiesError"); jar.set.push([n, v]); } }) }));
vi.mock("@supabase/ssr", () => ({ createServerClient: (_u: string, _k: string, o: { global: { fetch: typeof fetch } }) => { jar.fetcher = o.global.fetch; return {}; } }));

describe("the server's client", () => {
  beforeEach(() => { jar.set = []; vi.stubGlobal("fetch", vi.fn(async () => api({ code: "PT401" }))); });
  const ask = async (headers: Record<string, string>, opts?: { mark?: boolean }, url = "http://x/rest/v1/companies") => {
    jar.headers = new Headers(headers);
    await (await import("@/lib/supabase/server")).createServerClient(opts);
    return jar.fetcher!(url);
  };
  it("an action and a route handler leave the mark; a page does not (it leaves itself), nor the till (it must stay)", async () => {
    expect((await (await ask({ "next-action": "a", [PATH_HEADER]: "/c1" })).json()).details).toContain('"where":"action"');
    expect(jar.set.map((x) => x[0])).toEqual(["mz_closed"]);
    await ask({ [PATH_HEADER]: "/api/alerts/counts" });
    expect(jar.set).toHaveLength(2);
    await ask({ [PATH_HEADER]: "/c1/sales" });
    await ask({ "next-action": "a", [PATH_HEADER]: "/pos/t1" }, { mark: false });
    expect(jar.set).toHaveLength(2);
  });
  it("the page that Next draws again after the action is a page: it leaves", async () => {
    jar.sealed = true;
    try {
      expect((await (await ask({ "next-action": "a", [PATH_HEADER]: "/c1" })).json()).details).toContain('"where":"page"');
    } finally {
      jar.sealed = false;
    }
  });
  it("Supabase Auth's and Storage's own answers pass as they are", async () => {
    expect(await (await ask({}, {}, "http://x/auth/v1/user")).json()).toEqual({ code: "PT401" });
  });
});
