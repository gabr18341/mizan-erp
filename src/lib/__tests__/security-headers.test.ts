import { describe, expect, it } from "vitest";
import nextConfig from "../../../next.config";
import { contentSecurityPolicy, securityHeaders } from "../security-headers";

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

  // T005 Task 13b part B
  it("HSTS for at least a year, subdomains included, on every route", () => {
    const hsts = value(rules, "/:path*", "Strict-Transport-Security") ?? "";
    expect(Number(/max-age=(\d+)/.exec(hsts)?.[1])).toBeGreaterThanOrEqual(31_536_000);
    expect(hsts).toMatch(/includeSubDomains/);
  });

  it("the full CSP is report-only on every route (nonces would break cacheComponents); the enforced one stays frame-ancestors", () => {
    expect(value(rules, "/:path*", "Content-Security-Policy-Report-Only")).toBe(contentSecurityPolicy());
    expect(value(rules, "/:path*", "Content-Security-Policy")).toBe("frame-ancestors 'none'");
  });

  describe("contentSecurityPolicy", () => {
    const parse = (p: string) => Object.fromEntries(p.split("; ").map((d) => { const [k, ...v] = d.split(" "); return [k, v]; }));
    const prod = parse(contentSecurityPolicy({ NEXT_PUBLIC_SUPABASE_URL: "https://abc.supabase.co", NODE_ENV: "production", VERCEL_ENV: "production" }));

    it("allows the app, the Supabase project (https + wss), Turnstile, blob:/data: images, the same-origin service worker", () => {
      expect(prod["default-src"]).toEqual(["'self'"]);
      expect(prod["connect-src"]).toEqual(expect.arrayContaining(["'self'", "https://abc.supabase.co", "wss://abc.supabase.co"]));
      expect(prod["img-src"]).toEqual(expect.arrayContaining(["'self'", "blob:", "data:", "https://abc.supabase.co"]));
      expect(prod["script-src"]).toContain("https://challenges.cloudflare.com");
      expect(prod["frame-src"]).toEqual(["https://challenges.cloudflare.com"]);
      expect(prod["worker-src"]).toEqual(["'self'"]);
    });

    it("blocks plugins, base hijack, foreign form targets and framing; no eval in production", () => {
      expect(prod["object-src"]).toEqual(["'none'"]);
      expect(prod["base-uri"]).toEqual(["'self'"]);
      expect(prod["form-action"]).toEqual(["'self'"]);
      expect(prod["frame-ancestors"]).toEqual(["'none'"]);
      expect(prod["script-src"]).not.toContain("'unsafe-eval'");
      expect(Object.values(prod).flat()).not.toContain("*");
    });

    it("development adds eval and the hot-reload socket; a preview adds the Vercel toolbar; production has neither", () => {
      const dev = parse(contentSecurityPolicy({ NEXT_PUBLIC_SUPABASE_URL: "http://127.0.0.1:54321", NODE_ENV: "development" }));
      expect(dev["script-src"]).toContain("'unsafe-eval'");
      expect(dev["connect-src"]).toEqual(expect.arrayContaining(["ws:", "http://127.0.0.1:54321", "ws://127.0.0.1:54321"]));
      const preview = parse(contentSecurityPolicy({ NEXT_PUBLIC_SUPABASE_URL: "https://abc.supabase.co", VERCEL_ENV: "preview" }));
      expect(preview["script-src"]).toContain("https://vercel.live");
      expect(prod["script-src"]).not.toContain("https://vercel.live");
    });

    it("a missing or malformed Supabase URL drops only that source", () => {
      const none = parse(contentSecurityPolicy({ NEXT_PUBLIC_SUPABASE_URL: "not a url" }));
      expect(none["connect-src"]).toEqual(["'self'", "https://challenges.cloudflare.com"]);
    });
  });

  it("next.config wires it through headers()", async () => {
    expect(await nextConfig.headers?.()).toEqual(rules);
  });
});
