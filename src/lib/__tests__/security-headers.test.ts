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

  it("invite links send no referrer to other sites, and that rule comes after the global one so it wins", () => {
    expect(value(rules, "/invite/:path*", "Referrer-Policy")).toBe("same-origin");
    expect(rules.findIndex((r) => r.source === "/invite/:path*")).toBeGreaterThan(rules.findIndex((r) => r.source === "/:path*"));
  });

  it("emailed-link pages (/auth/*) send no referrer to other sites either: their URL carries a one-time token", () => {
    expect(value(rules, "/auth/:path*", "Referrer-Policy")).toBe("same-origin");
    expect(rules.findIndex((r) => r.source === "/auth/:path*")).toBeGreaterThan(rules.findIndex((r) => r.source === "/:path*"));
  });

  it("share links send no referrer at all and are not indexed: the token in the path is the whole secret", () => {
    expect(value(rules, "/share/:path*", "Referrer-Policy")).toBe("no-referrer");
    expect(value(rules, "/share/:path*", "X-Robots-Tag")).toBe("noindex, nofollow, noarchive");
    expect(rules.findIndex((r) => r.source === "/share/:path*")).toBeGreaterThan(rules.findIndex((r) => r.source === "/:path*"));
  });

  it("the POS service worker (/serwist/sw.js) may control /pos/, outside its own folder", () => {
    expect(value(rules, "/serwist/:path*", "Service-Worker-Allowed")).toBe("/");
  });

  it("never uses no-referrer on a route that POSTs (it makes the browser send Origin: null, which the same-origin checks refuse)", () => {
    // /auth/* hosts the confirm form POST; /invite/* hosts the accept Server Action. Every rule that can match them is checked.
    const matches = (source: string) => ["/auth/verify", "/invite/x"].some((path) => new RegExp(`^${source.replace(/:path\*/, ".*")}$`).test(path));
    for (const rule of rules.filter((r) => matches(r.source))) {
      for (const h of rule.headers.filter((x) => x.key === "Referrer-Policy")) {
        expect(h.value, `${rule.source}`).not.toBe("no-referrer");
        expect(h.value, `${rule.source}`).not.toMatch(/no-referrer(?!-when)/);
      }
    }
  });

  it("next.config wires it through headers()", async () => {
    expect(await nextConfig.headers?.()).toEqual(rules);
  });
});
