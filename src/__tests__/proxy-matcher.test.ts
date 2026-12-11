import { describe, expect, it, vi } from "vitest";

vi.mock("@supabase/ssr", () => ({ createServerClient: () => ({}) }));
import { config } from "../proxy";

// Next compiles `matcher` with path-to-regexp; the one entry here is a plain negative-lookahead regex after the leading slash.
const re = new RegExp(`^${config.matcher[0]}$`);

describe("proxy matcher", () => {
  it("lets /robots.txt bypass the proxy (no session refresh, no /login redirect)", () => {
    expect(re.test("/robots.txt")).toBe(false);
  });
  it("still runs on app routes and on a path that only starts like robots.txt", () => {
    for (const p of ["/", "/login", "/co/sales", "/api/x", "/robots.txt.bak", "/robots"]) expect(re.test(p)).toBe(true);
  });
  it("keeps the existing static exclusions", () => {
    for (const p of ["/_next/static/a.js", "/favicon.ico", "/logo.png"]) expect(re.test(p)).toBe(false);
  });
});
