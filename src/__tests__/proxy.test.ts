import { beforeEach, describe, expect, it, vi } from "vitest";
import { NextRequest } from "next/server";

const ssr = vi.hoisted(() => ({ rotate: false, claims: null as unknown }));
const NO_CACHE = {
  "Cache-Control": "private, no-cache, no-store, must-revalidate, max-age=0",
  Expires: "0",
  Pragma: "no-cache",
};
vi.mock("@supabase/ssr", () => ({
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
        return { data: ssr.claims, error: null };
      },
    },
  }),
}));

import { proxy } from "../proxy";

const req = (path: string) => new NextRequest(`http://localhost${path}`);

beforeEach(() => {
  ssr.rotate = false;
  ssr.claims = null;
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
});
