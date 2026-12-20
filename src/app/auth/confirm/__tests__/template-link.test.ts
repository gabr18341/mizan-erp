import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { describe, expect, it, vi } from "vitest";
import { NextRequest } from "next/server";

vi.mock("@/features/platform/service", () => ({ platformService: { confirmEmail: vi.fn() } }));
import { GET } from "../route";

// The confirmation email cannot be triggered on the local stack (confirmation is off there), so the template is rendered
// here with the same substitutions GoTrue makes ({{ .SiteURL }}, {{ .TokenHash }}, {{ .RedirectTo }}), the link is taken
// from the HTML like a mail client would, and fed to the real route: `next` must survive from emailRedirectTo to the page.
const root = fileURLToPath(new URL("../../../../../", import.meta.url));
const render = (file: string, vars: Record<string, string>) =>
  readFileSync(`${root}supabase/templates/${file}`, "utf8").replace(/\{\{\s*\.(\w+)\s*\}\}/g, (_, k: string) => vars[k] ?? "");
const firstLink = (html: string) => html.match(/href="([^"]+)"/)![1].replace(/&amp;/g, "&");

describe("rendered confirmation template -> /auth/confirm", () => {
  const vars = { SiteURL: "https://app.example", TokenHash: "abc123" };

  it("the link has the documented shape, and an invite next survives to the confirm page", async () => {
    const link = firstLink(render("confirmation.html", { ...vars, RedirectTo: "https://app.example/invite/tok-1" }));
    const url = new URL(link);
    expect(url.origin + url.pathname).toBe("https://app.example/auth/confirm");
    expect(url.searchParams.get("token_hash")).toBe("abc123");
    expect(url.searchParams.get("type")).toBe("signup");
    expect(url.searchParams.get("next")).toBe("https://app.example/invite/tok-1");
    const res = await GET(new NextRequest(link));
    const to = new URL(res.headers.get("location")!);
    expect(to.pathname).toBe("/auth/verify");
    expect(to.searchParams.get("next")).toBe("/invite/tok-1");
  });

  it("when GoTrue falls back to the Site URL, next is the site root and the app routes it to onboarding", async () => {
    const link = firstLink(render("confirmation.html", { ...vars, RedirectTo: "https://app.example" }));
    const res = await GET(new NextRequest(link));
    expect(new URL(res.headers.get("location")!).searchParams.get("next")).toBe("/");
  });

  it("a RedirectTo on another host (allow-list mistake) is dropped", async () => {
    const link = firstLink(render("confirmation.html", { ...vars, RedirectTo: "https://evil.example/invite/x" }));
    const res = await GET(new NextRequest(link));
    expect(new URL(res.headers.get("location")!).searchParams.get("next")).toBe("/");
  });

  it("the other templates render links that reach the confirm page with their own type", async () => {
    for (const [file, type, next] of [["recovery.html", "recovery", "/reset-password"], ["email_change.html", "email_change", "/"]] as const) {
      const res = await GET(new NextRequest(firstLink(render(file, { ...vars, Email: "a@example.com", NewEmail: "c@example.com" }))));
      const to = new URL(res.headers.get("location")!);
      expect(to.searchParams.get("type"), file).toBe(type);
      expect(to.searchParams.get("next"), file).toBe(next);
    }
  });
});
