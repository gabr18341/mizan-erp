import { beforeEach, describe, expect, it, vi } from "vitest";
import { NextRequest } from "next/server";

const ssr = vi.hoisted(() => ({ rotate: false, claims: null as unknown, error: null as unknown }));
const NO_CACHE = {
  "Cache-Control": "private, no-cache, no-store, must-revalidate, max-age=0",
  Expires: "0",
  Pragma: "no-cache",
};
// the real cookie helpers (combineChunks, stringFromBase64URL: the two-step gate reads the session cookie); only the client is mocked
vi.mock("@supabase/ssr", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@supabase/ssr")>()),
  createServerClient: (
    _url: string,
    _key: string,
    opts: { cookies: { setAll: (c: unknown[], h: Record<string, string>) => void } },
  ) => ({
    auth: {
      getClaims: async () => {
        if (ssr.rotate) {
          opts.cookies.setAll([{ name: "sb-token", value: "rotated", options: { path: "/" } }], NO_CACHE);
        }
        return { data: ssr.claims, error: ssr.error };
      },
    },
  }),
}));

import { createChunks, stringToBase64URL } from "@supabase/ssr";
import { proxy } from "../proxy";

process.env.NEXT_PUBLIC_SUPABASE_URL = "https://abc.supabase.co";
/** The session cookie @supabase/ssr writes (sb-<project>-auth-token, base64url JSON), with or without a verified authenticator. */
const sessionCookie = (verified: boolean) =>
  `sb-abc-auth-token=base64-${stringToBase64URL(JSON.stringify({ access_token: "a", refresh_token: "r", expires_at: 9e9,
    user: { id: "u", factors: verified ? [{ id: "f", factor_type: "totp", status: "verified" }] : [] } }))}`;
const req = (path: string, method = "GET", cookie?: string) =>
  new NextRequest(`http://localhost${path}`, { method, headers: cookie ? { cookie } : {} });

beforeEach(() => {
  ssr.rotate = false;
  ssr.claims = null;
  ssr.error = null;
});

describe("proxy", () => {
  it("applies rotated cookies and no-cache headers to the pass-through response", async () => {
    ssr.rotate = true;
    ssr.claims = { claims: { sub: "u" } };
    const res = await proxy(req("/co/sales"));
    expect(res.headers.get("x-middleware-next")).toBe("1");
    expect(res.cookies.get("sb-token")?.value).toBe("rotated");
    expect(res.headers.get("cache-control")).toBe(NO_CACHE["Cache-Control"]);
    expect(res.headers.get("pragma")).toBe("no-cache");
  });

  it("carries rotated cookies and no-cache headers onto the login redirect", async () => {
    ssr.rotate = true;
    const res = await proxy(req("/co/sales"));
    expect(res.status).toBe(307);
    expect(new URL(res.headers.get("location")!).pathname).toBe("/login");
    expect(res.cookies.get("sb-token")?.value).toBe("rotated");
    expect(res.headers.get("cache-control")).toBe(NO_CACHE["Cache-Control"]);
    expect(res.headers.get("expires")).toBe("0");
  });

  it("T010: a session that is over is said on the sign-in page; a visitor without one, or a server that did not answer, is not told so", async () => {
    const to = async (path: string, cookie?: string) => { const u = new URL((await proxy(req(path, "GET", cookie))).headers.get("location")!); return u.pathname + u.search; };
    expect(await to("/co/sales?q=1", sessionCookie(false))).toBe("/login?closed=1&next=%2Fco%2Fsales%3Fq%3D1");
    expect(await to("/co/sales")).toBe("/login?next=%2Fco%2Fsales");
    ssr.error = { name: "AuthRetryableFetchError" };
    expect(await to("/co/sales", sessionCookie(false))).toBe("/login?next=%2Fco%2Fsales");
  });

  it("T010: requests beside each other: the first answer takes the dead session away and leaves a mark, so the next, which has none, is told why; the sign-in page takes the mark back once it is on the screen", async () => {
    const first = await proxy(req("/api/alerts/counts", "GET", sessionCookie(false)));
    expect([first.status, first.cookies.get("mz_closed")?.value]).toEqual([401, "1"]);
    const next = await proxy(req("/co/sales", "GET", "mz_closed=1"));
    expect(new URL(next.headers.get("location")!).search).toBe("?closed=1&next=%2Fco%2Fsales");
    const seen = req("/login?closed=1", "GET", "mz_closed=1");
    seen.headers.set("sec-fetch-dest", "document");
    expect((await proxy(seen)).cookies.get("mz_closed")?.value).toBe("");
    expect((await proxy(req("/login?closed=1", "GET", "mz_closed=1"))).cookies.get("mz_closed")).toBeUndefined();
    ssr.error = { name: "AuthRetryableFetchError" };
    expect((await proxy(req("/api/alerts/counts", "GET", sessionCookie(false)))).cookies.get("mz_closed")).toBeUndefined();
  });

  it("T010: a pressed form stays on its page: its action runs, signed out, and the answer says why; the till's upload is led away as before (it asks for itself)", async () => {
    const press = (path: string, cookie?: string) => { const r = req(path, "POST", cookie); r.headers.set("next-action", "a1"); return proxy(r); };
    for (const cookie of [sessionCookie(false), undefined]) {
      const res = await press("/co/settings/pos-pin", cookie);
      expect([res.status, res.headers.get("x-middleware-next"), res.headers.get("x-mz-closed"), res.headers.get("location")]).toEqual([200, "1", "1", null]);
    }
    expect((await press("/pos/t1?company=c1", sessionCookie(false))).status).toBe(307);
    ssr.claims = { claims: { sub: "u", aal: "aal1" } };
    expect((await press("/co/settings/pos-pin", sessionCookie(false))).headers.get("x-mz-closed")).toBeNull();
  });

  it("T010: a token that still reads well while the API refuses it: the mark leads the next page to /auth/closed, never an /api call, a POST or a public page", async () => {
    ssr.claims = { claims: { sub: "u", aal: "aal1" } };
    const marked = `${sessionCookie(false)}; mz_closed=1`;
    const u = new URL((await proxy(req("/co/sales?q=1", "GET", marked))).headers.get("location")!);
    expect(u.pathname + u.search).toBe("/auth/closed?next=%2Fco%2Fsales%3Fq%3D1");
    for (const r of [req("/api/alerts/counts", "GET", marked), req("/co/sales", "POST", marked), req("/login", "GET", marked), req("/auth/closed", "GET", marked), req("/co/sales", "GET", sessionCookie(false))]) {
      expect((await proxy(r)).headers.get("x-middleware-next"), r.url).toBe("1");
    }
  });

  it("T010: the page's own path goes to the server's reads, whatever the browser sent under that name", async () => {
    ssr.claims = { claims: { sub: "u", aal: "aal1" } };
    const r = req("/co/sales?q=1");
    r.headers.set("x-mz-path", "//evil.example");
    expect((await proxy(r)).headers.get("x-middleware-request-x-mz-path")).toBe("/co/sales?q=1");
  });

  it("returns 401 JSON for signed-out /api requests instead of redirecting", async () => {
    const res = await proxy(req("/api/inventory/items?q=a"));
    expect(res.status).toBe(401);
    expect(await res.json()).toEqual({ ok: false, code: "NOT_AUTHENTICATED" });
  });

  it("lets public paths through when signed out", async () => {
    const res = await proxy(req("/login"));
    expect(res.headers.get("x-middleware-next")).toBe("1");
  });

  it("lets the new auth pages through when signed out, /reset-password included (the page redirects, not the proxy)", async () => {
    for (const path of ["/auth/confirm?token_hash=h&type=signup", "/auth/verify?token_hash=h&type=signup", "/forgot-password", "/reset-password", "/check-email"]) {
      const res = await proxy(req(path));
      expect(res.headers.get("x-middleware-next"), path).toBe("1");
    }
  });

  it("does not make look-alike paths public", async () => {
    for (const path of ["/auth", "/auth/confirmx", "/auth/other", "/reset-passwords", "/forgot-password-x"]) {
      const res = await proxy(req(path));
      expect(res.status, path).toBe(307);
      expect(new URL(res.headers.get("location")!).pathname, path).toBe("/login");
    }
  });

  it("keeps the original path as ?next= on the login redirect", async () => {
    const res = await proxy(req("/co-1/settings/members?x=1"));
    const loc = new URL(res.headers.get("location")!);
    expect(loc.pathname).toBe("/login");
    expect(loc.searchParams.get("next")).toBe("/co-1/settings/members?x=1");
  });

  it("sends the bare root to /login without a next param", async () => {
    const loc = new URL((await proxy(req("/"))).headers.get("location")!);
    expect(loc.search).toBe("");
  });

  // T005 Task 13b: two-step verification
  describe("the two-step gate", () => {
    it("an aal1 session of an account with a verified authenticator goes to /two-step, keeping the page asked for", async () => {
      ssr.claims = { claims: { sub: "u", aal: "aal1" } };
      const loc = new URL((await proxy(req("/co/sales/new?x=1", "GET", sessionCookie(true)))).headers.get("location")!);
      expect(loc.pathname).toBe("/two-step");
      expect(loc.searchParams.get("next")).toBe("/co/sales/new?x=1");
    });

    it("carries rotated cookies onto that redirect", async () => {
      ssr.rotate = true;
      ssr.claims = { claims: { sub: "u", aal: "aal1" } };
      const res = await proxy(req("/co", "GET", sessionCookie(true)));
      expect(res.status).toBe(307);
      expect(res.cookies.get("sb-token")?.value).toBe("rotated");
    });

    it("lets through aal2, an account without an authenticator, /two-step itself, /api, a Server Action POST and the public pages", async () => {
      ssr.claims = { claims: { sub: "u", aal: "aal2" } };
      expect((await proxy(req("/co", "GET", sessionCookie(true)))).headers.get("x-middleware-next")).toBe("1");
      ssr.claims = { claims: { sub: "u", aal: "aal1" } };
      expect((await proxy(req("/co", "GET", sessionCookie(false)))).headers.get("x-middleware-next")).toBe("1");
      expect((await proxy(req("/co", "GET"))).headers.get("x-middleware-next")).toBe("1");
      for (const [path, method] of [["/two-step?next=%2Fco", "GET"], ["/api/pos/delta", "GET"], ["/co/sales/new", "POST"], ["/login", "GET"]]) {
        expect((await proxy(req(path, method, sessionCookie(true)))).headers.get("x-middleware-next"), `${method} ${path}`).toBe("1");
      }
    });

    it("reads the session cookie as @supabase/ssr writes it: split over chunks, or plain JSON; anything unreadable means no redirect", async () => {
      ssr.claims = { claims: { sub: "u", aal: "aal1" } };
      const json = (factors: { status: string }[]) =>
        JSON.stringify({ access_token: "a".repeat(8000), refresh_token: "r", expires_at: 9e9, user: { id: "u", factors } });
      const chunks = createChunks("sb-abc-auth-token", `base64-${stringToBase64URL(json([{ status: "verified" }]))}`);
      expect(chunks.length).toBeGreaterThan(1);
      const cookie = chunks.map((c) => `${c.name}=${c.value}`).join("; ");
      expect((await proxy(req("/co", "GET", cookie))).status).toBe(307);
      expect((await proxy(req("/co", "GET", `sb-abc-auth-token=${encodeURIComponent(json([{ status: "verified" }]))}`))).status).toBe(307);
      // an unverified factor, another project's cookie, garbage: through
      for (const c of [`sb-abc-auth-token=base64-${stringToBase64URL(json([{ status: "unverified" }]))}`,
        `sb-other-auth-token=base64-${stringToBase64URL(json([{ status: "verified" }]))}`, "sb-abc-auth-token=base64-%%%"]) {
        expect((await proxy(req("/co", "GET", c))).headers.get("x-middleware-next"), c.slice(0, 30)).toBe("1");
      }
    });

    it("reads the factors without getSession's user, so no 'could be insecure' warning is logged (fix round 1)", async () => {
      const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
      ssr.claims = { claims: { sub: "u", aal: "aal1" } };
      await proxy(req("/co", "GET", sessionCookie(true)));
      await proxy(req("/co", "GET", sessionCookie(false)));
      expect(warn).not.toHaveBeenCalled();
      warn.mockRestore();
    });
  });
});
