import { beforeEach, describe, expect, it, vi } from "vitest";
import { NextRequest } from "next/server";
import { stringToBase64URL } from "@supabase/ssr";
import { proxy } from "@/proxy";

// PX-1: what the proxy answers to each kind of request when a session ENDED: the browser still brings it, and Supabase Auth refuses it. The real clients of
// @supabase/ssr over a fetch that answers as Supabase Auth does; nothing here clears a cookie beforehand.
process.env.NEXT_PUBLIC_SUPABASE_URL = "https://abc.supabase.co";
process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY = "k";
const NAME = "sb-abc-auth-token";
const part = (v: object) => stringToBase64URL(JSON.stringify(v));
const session = (exp: number, more: object = {}) => `base64-${part({ access_token: `${part({ alg: "HS256", typ: "JWT" })}.${part({ sub: "u", exp })}.${stringToBase64URL("s")}`, refresh_token: "r", token_type: "bearer", expires_in: 3600, expires_at: exp, user: { id: "u" }, ...more })}`;
const [EXPIRED, FRESH] = [session(1_000), session(9e9)];
const auth = vi.fn();
const answers = (status: number, code: string) => auth.mockImplementation(async () => Response.json({ code, message: code }, { status, headers: { "x-supabase-api-version": "2024-01-01" } }));

const ask = async (path: string, { method = "GET", cookie = `${NAME}=${EXPIRED}`, ...headers }: Record<string, string> = {}) => {
  const res = await proxy(new NextRequest(`https://app.test${path}`, { method, headers: { ...(cookie ? { cookie } : {}), ...headers } }));
  const set = res.headers.getSetCookie();
  const passed = res.headers.get("x-middleware-next") === "1";
  return {
    status: res.status, passed, to: res.headers.get("location")?.replace("https://app.test", "") ?? null, closed: res.headers.get("x-mz-closed"),
    cleared: set.some((c) => c.startsWith(`${NAME}=;`)), marked: set.some((c) => c.startsWith("mz_closed=1")),
    // Next draws the page of an action again when the proxy hands it any cookie
    redraws: res.headers.has("x-middleware-set-cookie"),
    /** the session the page, the action or the route handler behind the proxy receives */
    given: passed ? /sb-abc-auth-token[^=]*=[^;]+/.test(res.headers.get("x-middleware-request-cookie") ?? "") : null,
  };
};
const press = { method: "POST", "next-action": "a1" };
const led = (to: string) => ({ status: 307, passed: false, to, closed: null, cleared: true, marked: true, redraws: true, given: null });
const stays = { status: 200, passed: true, to: null, closed: "1", cleared: false, marked: false, redraws: false, given: false };

beforeEach(() => { vi.stubGlobal("fetch", auth); auth.mockReset(); answers(400, "refresh_token_not_found"); });

describe("a session that ended, by kind of request (PX-1)", () => {
  it("a pressed form: goes on signed out, the answer says why, and no cookie is written, so the page is not drawn again", async () => {
    expect(await ask("/c1/purchases/suppliers/new", press)).toEqual(stays);
    expect(auth).toHaveBeenCalledTimes(1); // the renewal was asked for, and refused
  });
  it("the same for a session split over several cookies, and the person's other cookies go on with the request", async () => {
    const [a, b] = [EXPIRED.slice(0, 100), EXPIRED.slice(100)];
    const res = await proxy(new NextRequest("https://app.test/c1/sales/new", { method: "POST", headers: { "next-action": "a1", cookie: `${NAME}.0=${a}; mizan_locale=en; ${NAME}.1=${b}` } }));
    expect(res.headers.get("x-middleware-request-cookie")).toBe("mizan_locale=en");
    expect([res.headers.getSetCookie(), res.headers.get("x-mz-closed")]).toEqual([[], "1"]);
  });
  it("a refusal that leaves the cookies as they are (a banned account, a token that is not ours): the action does not receive the session either", async () => {
    answers(403, "user_banned");
    expect(await ask("/c1/purchases/suppliers/new", { ...press, cookie: `${NAME}=${FRESH}` })).toEqual(stays);
  });
  it("everything else ends as before: led to the sign-in page or told 401, the dead session cleared and the mark left", async () => {
    expect(await ask("/c1/sales?q=1")).toEqual(led("/login?closed=1&next=%2Fc1%2Fsales%3Fq%3D1"));
    expect(await ask("/c1/sales", { rsc: "1" })).toEqual(led("/login?closed=1&next=%2Fc1%2Fsales"));
    expect(await ask("/c1/sales", { method: "POST" })).toEqual(led("/login?closed=1&next=%2Fc1%2Fsales"));
    expect(await ask("/c1/sales", { "next-action": "a1" })).toEqual(led("/login?closed=1&next=%2Fc1%2Fsales")); // the header on a GET is no press
    expect(await ask("/admin")).toEqual(led("/login?closed=1&next=%2Fadmin"));
    expect(await ask("/pos/t1", press)).toEqual(led("/login?closed=1&next=%2Fpos%2Ft1"));
    for (const path of ["/api/pos/session", "/api/alerts/counts"]) expect(await ask(path), path).toEqual({ ...led(""), status: 401, to: null });
  });
  it("the public pages open and the dead session is cleared there, also by their own forms (the sign-in, the invitation)", async () => {
    for (const path of ["/login", "/invite", "/auth/closed", "/reset-password"]) for (const how of [{}, press]) {
      expect(await ask(path, how), path).toEqual({ status: 200, passed: true, to: null, closed: null, cleared: true, marked: true, redraws: true, given: false });
    }
  });
  it("no session at all: a pressed form is told so as before", async () => {
    expect(await ask("/c1/sales/new", { ...press, cookie: "" })).toEqual(stays);
  });
  it("what a browser sends under the header's name changes nothing, and `next` leads to no other site", async () => {
    expect(await ask("/c1/sales", { "x-mz-closed": "1" })).toEqual(led("/login?closed=1&next=%2Fc1%2Fsales"));
    expect((await ask("//evil.example/x")).to).not.toContain("evil");
  });
  it("Supabase Auth does not answer: nobody knows, so nothing is cleared and nobody is told that his session was closed", async () => {
    for (const [status, code] of [[429, "over_request_rate_limit"], [503, "unavailable"]] as const) {
      answers(status, code);
      expect(await ask("/c1/sales/new", press), code).toEqual({ ...stays, closed: null, given: true });
    }
  }, 60_000);
  it("a renewal that is granted during the press: the action receives the new session and the browser keeps it", async () => {
    auth.mockImplementation(async (input: RequestInfo | URL) => Response.json(String(input).includes("/token") ? { access_token: `${part({ alg: "HS256" })}.${part({ sub: "u", exp: 9e9 })}.${stringToBase64URL("s")}`, refresh_token: "r2", token_type: "bearer", expires_in: 3600, expires_at: 9e9, user: { id: "u" } } : { id: "u" }));
    expect(await ask("/c1/sales/new", press)).toEqual({ status: 200, passed: true, to: null, closed: null, cleared: false, marked: false, redraws: true, given: true });
  });
  it("the question the dialog asks clears only a session that Supabase Auth has just refused: one that lives, one that is renewed and one nobody can judge stay", async () => {
    const through = { status: 200, passed: true, to: null, closed: null, cleared: false, marked: false, redraws: false, given: true };
    auth.mockImplementation(async () => Response.json({ id: "u" }));
    expect(await ask("/api/pos/session", { cookie: `${NAME}=${FRESH}` })).toEqual(through);
    auth.mockImplementation(async (input: RequestInfo | URL) => Response.json(String(input).includes("/token") ? JSON.parse(Buffer.from(FRESH.slice(7), "base64url").toString()) : { id: "u" }));
    expect(await ask("/api/pos/session")).toEqual({ ...through, redraws: true });
    answers(429, "over_request_rate_limit");
    expect(await ask("/api/pos/session")).toMatchObject({ status: 401, cleared: false, marked: false });
    expect(await ask("/api/pos/session", { cookie: "" })).toMatchObject({ status: 401, cleared: false, marked: false });
  });
});
