import { beforeEach, describe, expect, it, vi } from "vitest";
import { NextRequest } from "next/server";

const service = vi.hoisted(() => ({ confirmEmail: vi.fn() }));
vi.mock("@/features/platform/service", () => ({ platformService: service }));

import { GET } from "../route";

const get = (qs: string) => GET(new NextRequest(`https://app.example/auth/confirm${qs}`));
const location = (res: Response) => new URL(res.headers.get("location")!);

beforeEach(() => {
  vi.resetAllMocks();
  service.confirmEmail.mockResolvedValue({ ok: true, data: null, warnings: [] });
});

describe("GET /auth/confirm", () => {
  it("verifies the token hash with the type, then redirects to the safe next", async () => {
    const res = await get("?token_hash=h1&type=signup&next=/onboarding");
    expect(service.confirmEmail).toHaveBeenCalledWith("h1", "signup");
    expect(res.status).toBe(307);
    expect(location(res).origin + location(res).pathname).toBe("https://app.example/onboarding");
    expect(res.headers.get("cache-control")).toBe("private, no-store");
  });

  it("keeps a query string inside next", async () => {
    const res = await get("?token_hash=h1&type=email_change&next=/co-1/settings%3Ftab%3Da");
    expect(location(res).pathname + location(res).search).toBe("/co-1/settings?tab=a");
  });

  it("recovery goes to /reset-password whatever next says", async () => {
    const res = await get("?token_hash=h1&type=recovery&next=/onboarding");
    expect(service.confirmEmail).toHaveBeenCalledWith("h1", "recovery");
    expect(location(res).pathname).toBe("/reset-password");
  });

  it("an off-site next falls back to / (open redirect)", async () => {
    for (const next of ["https://evil.example", "//evil.example", "/%2fevil.example", "/\\evil.example"]) {
      const res = await get(`?token_hash=h1&type=signup&next=${encodeURIComponent(next)}`);
      expect(location(res).origin, next).toBe("https://app.example");
      expect(location(res).pathname, next).toBe("/");
    }
  });

  it("a failed verification (expired or used link) goes to /login?error=link_invalid", async () => {
    service.confirmEmail.mockResolvedValue({ ok: false, code: "UNKNOWN" });
    const res = await get("?token_hash=h1&type=signup&next=/onboarding");
    expect(location(res).pathname).toBe("/login");
    expect(location(res).searchParams.get("error")).toBe("link_invalid");
  });

  it("a missing hash, a missing or unknown type never reach Supabase", async () => {
    for (const qs of ["", "?type=signup", "?token_hash=h1", "?token_hash=h1&type=sms", "?token_hash=&type=signup"]) {
      const res = await get(qs);
      expect(location(res).searchParams.get("error"), qs).toBe("link_invalid");
    }
    expect(service.confirmEmail).not.toHaveBeenCalled();
  });
});
