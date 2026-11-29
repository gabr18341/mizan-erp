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
});
