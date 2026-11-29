import { describe, expect, it } from "vitest";
import nextConfig from "../../../next.config";
import { securityHeaders } from "../security-headers";

const value = (rules: ReturnType<typeof securityHeaders>, source: string, key: string) =>
  rules.find((r) => r.source === source)?.headers.find((h) => h.key === key)?.value;

describe("security headers", () => {
  const rules = securityHeaders();

  it("sets the five headers on every route", () => {
    expect(value(rules, "/:path*", "Content-Security-Policy")).toBe("frame-ancestors 'none'");
    expect(value(rules, "/:path*", "X-Frame-Options")).toBe("DENY");
    expect(value(rules, "/:path*", "X-Content-Type-Options")).toBe("nosniff");
    expect(value(rules, "/:path*", "Referrer-Policy")).toBe("strict-origin-when-cross-origin");
    expect(value(rules, "/:path*", "Permissions-Policy")).toBe("camera=(), microphone=(), geolocation=()");
  });

  it("the CSP carries only frame-ancestors (a full CSP is out of scope)", () => {
    expect(value(rules, "/:path*", "Content-Security-Policy")).not.toMatch(/script-src|default-src|;/);
  });

  it("invite links send no referrer, and that rule comes after the global one so it wins", () => {
    expect(value(rules, "/invite/:path*", "Referrer-Policy")).toBe("no-referrer");
    expect(rules.findIndex((r) => r.source === "/invite/:path*")).toBeGreaterThan(rules.findIndex((r) => r.source === "/:path*"));
  });

  it("emailed-link pages (/auth/*) send no referrer either: their URL carries a one-time token", () => {
    expect(value(rules, "/auth/:path*", "Referrer-Policy")).toBe("no-referrer");
    expect(rules.findIndex((r) => r.source === "/auth/:path*")).toBeGreaterThan(rules.findIndex((r) => r.source === "/:path*"));
  });

  it("next.config wires it through headers()", async () => {
    expect(await nextConfig.headers?.()).toEqual(rules);
  });
});
