import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";

const root = fileURLToPath(new URL("../../../", import.meta.url));
const read = (p: string) => readFileSync(`${root}${p}`, "utf8");

const TEMPLATES = [
  ["confirmation", "signup", "{{ .RedirectTo }}"],
  ["recovery", "recovery", "/reset-password"],
  ["email_change", "email_change", "/"],
] as const;

describe("auth email templates", () => {
  for (const [name, type, next] of TEMPLATES) {
    const html = read(`supabase/templates/${name}.html`);

    it(`${name}: token-hash link to /auth/confirm with type=${type} and next=${next}`, () => {
      expect(html).toContain(`{{ .SiteURL }}/auth/confirm?token_hash={{ .TokenHash }}&amp;type=${type}&amp;next=${next}`);
    });

    it(`${name}: Arabic first (rtl), an English line, no images or tracking pixels, no scripts`, () => {
      expect(html).toContain('<html lang="ar" dir="rtl">');
      expect(html).toMatch(/dir="ltr"[^>]*>[^<]*[A-Za-z]{3,}/);
      expect(html).not.toMatch(/<img|<script|<link|url\(|@import/i);
    });

    it(`${name}: wired in supabase/config.toml`, () => {
      const toml = read("supabase/config.toml");
      expect(toml).toContain(`[auth.email.template.${name}]`);
      expect(toml).toContain(`content_path = "./supabase/templates/${name}.html"`);
    });
  }

  // T010, ruling A: what an invited person is sent holds the code and nothing to press, so a press can never confirm an account somebody else began.
  describe("the code of the invitation page", () => {
    const code = read("supabase/templates/magic_link.html");
    const parts = /^\{\{ if eq \.RedirectTo \(printf "%s\/invite" \.SiteURL\) \}\}([\s\S]*)\{\{ else \}\}([\s\S]*)\{\{ end \}\}$/.exec(read("supabase/templates/confirmation.html"))!;

    it("magic_link: the code, no link and no button, in Arabic with an English line; it says to go back to the invitation page", () => {
      expect(code.match(/\{\{[^}]*\}\}/g)).toEqual(["{{ .Token }}"]);
      expect(code).not.toMatch(/<a\b|href|https?:|<img|<script|<link|url\(|@import/i);
      expect(code).toContain('<html lang="ar" dir="rtl">');
      expect(code).toContain("عُد إلى صفحة الدعوة");
      expect(code).toMatch(/dir="ltr"[^>]*>Go back to the invitation page/);
      expect(read("supabase/config.toml")).toMatch(/\[auth\.email\.template\.magic_link\]\nsubject = .+\ncontent_path = "\.\/supabase\/templates\/magic_link\.html"/);
    });

    it("confirmation: the same message for a request of the invitation page, the ordinary one (a link, no code) for every other", () => {
      expect(parts[1]).toBe(code);
      expect(parts[2]).toMatch(/^<!doctype html>/);
      expect(parts[2]).not.toContain("{{ .Token }}");
      expect(parts[2]).toContain("type=signup");
    });

    it("the code has 8 digits and lives an hour", () => {
      expect(read("supabase/config.toml")).toMatch(/\notp_length = 8\notp_expiry = 3600\n/);
    });
  });
});
