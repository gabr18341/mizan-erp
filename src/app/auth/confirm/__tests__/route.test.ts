import { beforeEach, describe, expect, it, vi } from "vitest";
import { NextRequest } from "next/server";

const service = vi.hoisted(() => ({ confirmEmail: vi.fn() }));
vi.mock("@/features/platform/service", () => ({ platformService: service }));

import { GET, POST } from "../route";

const ORIGIN = "https://app.example";
const get = (qs: string) => GET(new NextRequest(`${ORIGIN}/auth/confirm${qs}`));
const post = (fields: Record<string, string>, headers: Record<string, string> = { origin: ORIGIN, host: "app.example" }) =>
  POST(
    new NextRequest(`${ORIGIN}/auth/confirm`, {
      method: "POST",
      headers,
      body: new URLSearchParams(fields),
    }),
  );
const location = (res: Response) => new URL(res.headers.get("location")!);
const dest = (res: Response) => location(res).pathname + location(res).search;

beforeEach(() => {
  vi.resetAllMocks();
  service.confirmEmail.mockResolvedValue({ ok: true, data: { sessionId: "sid-1" }, warnings: [] });
});

describe("GET /auth/confirm changes nothing", () => {
  it("forwards to the /auth/verify page without touching Supabase", async () => {
    const res = await get("?token_hash=h1&type=signup&next=/onboarding");
    expect(service.confirmEmail).not.toHaveBeenCalled();
    expect(res.status).toBe(307);
    expect(location(res).pathname).toBe("/auth/verify");
    expect(location(res).searchParams.get("token_hash")).toBe("h1");
    expect(location(res).searchParams.get("type")).toBe("signup");
    expect(location(res).searchParams.get("next")).toBe("/onboarding");
    expect(res.headers.get("referrer-policy")).toBe("no-referrer");
    expect(res.headers.get("cache-control")).toBe("private, no-store");
  });

  it("normalizes an absolute same-origin next to a path, and drops a foreign one", async () => {
    expect(location(await get("?token_hash=h&type=signup&next=https%3A%2F%2Fapp.example%2Finvite%2Fabc")).searchParams.get("next")).toBe("/invite/abc");
    for (const next of ["https://evil.example/invite/abc", "https://app.example@evil.example/", "//evil.example", "/%2fevil.example"]) {
      const res = await get(`?token_hash=h&type=signup&next=${encodeURIComponent(next)}`);
      expect(location(res).searchParams.get("next"), next).toBe("/");
    }
  });

  it("recovery always carries next=/reset-password", async () => {
    const res = await get("?token_hash=h&type=recovery&next=/onboarding");
    expect(location(res).searchParams.get("next")).toBe("/reset-password");
  });

  it("a missing hash, a missing or unknown type go to /login?error=link_invalid", async () => {
    for (const qs of ["", "?type=signup", "?token_hash=h1", "?token_hash=h1&type=sms", "?token_hash=&type=signup"]) {
      expect(dest(await get(qs)), qs).toBe("/login?error=link_invalid");
    }
  });
});

describe("POST /auth/confirm verifies", () => {
  it("verifies the token hash with the type, then 303-redirects to the next", async () => {
    const res = await post({ token_hash: "h1", type: "signup", next: "/onboarding" });
    expect(service.confirmEmail).toHaveBeenCalledWith("h1", "signup");
    expect(res.status).toBe(303);
    expect(location(res).origin + dest(res)).toBe("https://app.example/onboarding");
    expect(res.headers.get("cache-control")).toBe("private, no-store");
  });

  it("keeps the invite through confirmation, also from an absolute same-origin url", async () => {
    expect(dest(await post({ token_hash: "h", type: "signup", next: "/invite/abc" }))).toBe("/invite/abc");
    expect(dest(await post({ token_hash: "h", type: "signup", next: "https://app.example/invite/abc" }))).toBe("/invite/abc");
    expect(dest(await post({ token_hash: "h", type: "email_change", next: "/co-1/settings?tab=a" }))).toBe("/co-1/settings?tab=a");
  });

  it("recovery goes to /reset-password whatever next says", async () => {
    expect(dest(await post({ token_hash: "h", type: "recovery", next: "/onboarding" }))).toBe("/reset-password");
  });

  it("an off-site next falls back to / (open redirect)", async () => {
    for (const next of ["https://evil.example", "https://app.example.evil.example/x", "https://app.example@evil.example/x", "//evil.example", "/%2fevil.example", "/\\evil.example"]) {
      const res = await post({ token_hash: "h", type: "signup", next });
      expect(location(res).origin, next).toBe(ORIGIN);
      expect(location(res).pathname, next).toBe("/");
    }
  });

  it("sets the recovery cookie (value = new session_id) only after a successful recovery verify", async () => {
    const res = await post({ token_hash: "h", type: "recovery", next: "/reset-password" });
    const c = res.headers.get("set-cookie")!;
    expect(c).toMatch(/^mz_recovery=sid-1;/);
    expect(c).toMatch(/Path=\/reset-password/i);
    expect(c).toMatch(/HttpOnly/i);
    expect(c).toMatch(/SameSite=lax/i);
    expect(c).toMatch(/Max-Age=900/);
    expect(c).toMatch(/Secure/i); // the test origin is https
  });

  it("no recovery cookie for other types, a failed verify, or a verify without a session id", async () => {
    for (const type of ["signup", "email", "email_change", "invite", "magiclink"]) {
      expect((await post({ token_hash: "h", type })).headers.get("set-cookie"), type).toBeNull();
    }
    service.confirmEmail.mockResolvedValue({ ok: false, code: "UNKNOWN" });
    expect((await post({ token_hash: "h", type: "recovery" })).headers.get("set-cookie")).toBeNull();
    service.confirmEmail.mockResolvedValue({ ok: true, data: { sessionId: null }, warnings: [] });
    expect((await post({ token_hash: "h", type: "recovery" })).headers.get("set-cookie")).toBeNull();
  });

  it("a failed verification (expired or used link) goes to /login?error=link_invalid", async () => {
    service.confirmEmail.mockResolvedValue({ ok: false, code: "UNKNOWN" });
    expect(dest(await post({ token_hash: "h1", type: "signup", next: "/onboarding" }))).toBe("/login?error=link_invalid");
  });

  it("a cross-site POST (foreign or missing Origin) never reaches Supabase", async () => {
    const cases: Record<string, string>[] = [
      { origin: "https://evil.example", host: "app.example" },
      { origin: "https://app.example.evil.example", host: "app.example" },
      { host: "app.example" },
      { origin: "null", host: "app.example" },
      { origin: "null", host: "app.example", "sec-fetch-site": "cross-site" },
      { origin: "https://evil.example", host: "app.example", "sec-fetch-site": "same-origin" }, // a wrong Origin is never rescued
      { host: "app.example", "sec-fetch-site": "same-site" },
    ];
    for (const headers of cases) {
      expect(dest(await post({ token_hash: "h1", type: "signup" }, headers)), JSON.stringify(headers)).toBe("/login?error=link_invalid");
    }
    expect(service.confirmEmail).not.toHaveBeenCalled();
  });

  it("accepts Sec-Fetch-Site: same-origin when Origin is absent or null", async () => {
    const cases: Record<string, string>[] = [
      { host: "app.example", "sec-fetch-site": "same-origin" },
      { origin: "null", host: "app.example", "sec-fetch-site": "same-origin" },
    ];
    for (const headers of cases) {
      expect(dest(await post({ token_hash: "h", type: "signup", next: "/onboarding" }, headers))).toBe("/onboarding");
    }
  });

  it("honours x-forwarded-host behind a proxy", async () => {
    const res = await post({ token_hash: "h", type: "signup", next: "/onboarding" }, { origin: ORIGIN, host: "internal:3000", "x-forwarded-host": "app.example" });
    expect(dest(res)).toBe("/onboarding");
  });

  it("missing or unknown fields never reach Supabase", async () => {
    const cases: Record<string, string>[] = [{}, { type: "signup" }, { token_hash: "h" }, { token_hash: "h", type: "sms" }];
    for (const fields of cases) {
      expect(dest(await post(fields)), JSON.stringify(fields)).toBe("/login?error=link_invalid");
    }
    expect(service.confirmEmail).not.toHaveBeenCalled();
  });
});
