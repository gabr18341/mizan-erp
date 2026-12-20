import { beforeEach, describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";

// Mizan missing fields M3 (migration 20270121000003): «بيانات الشركة» — the page's rules (the server's, said first), the action (zod, session,
// one RPC call with the fields that changed), the repository's reads, the dashboard notice, the fix link and the settings card.
const db = vi.hoisted(() => ({ getClaims: vi.fn(), rpc: vi.fn(), select: vi.fn(), columns: vi.fn() }));
vi.mock("@/lib/supabase/server", () => ({
  createServerClient: async () => ({
    auth: { getClaims: db.getClaims },
    rpc: db.rpc,
    from: () => ({ select: (cols: string) => { db.columns(cols); return { eq: () => ({ maybeSingle: db.select }) }; } }),
  }),
}));
vi.mock("@/lib/supabase/anon", () => ({ createAnonClient: () => ({}) }));
vi.mock("next/headers", () => ({ cookies: async () => ({ delete: vi.fn() }) }));
vi.mock("next/navigation", () => ({ redirect: vi.fn() }));

import { updateCompanyProfileAction } from "../actions";
import { platformRepo } from "../repository";
import { companyProfileSchema } from "../schemas";
import {
  cleanValue, PROFILE_FIELDS, PROFILE_MAX, profileIncomplete, profilePayload, profileProblem, serverProfileErrors, storedProfile,
} from "../company-profile";
import { canFix, fixHref } from "@/lib/nav/fix-links";
import { settingsSections } from "@/lib/nav/sections";
import type { ShellPermissions } from "@/types/platform";

const C = "00000000-0000-4000-8000-000000000001";

beforeEach(() => {
  vi.resetAllMocks();
  db.getClaims.mockResolvedValue({ data: { claims: { sub: "u1" } }, error: null });
});

describe("the page's rules (the server's limits, said before saving)", () => {
  it("blank is fine (not set); each text within its length; no control, line break or bidi character", () => {
    for (const f of PROFILE_FIELDS) expect(profileProblem(f, "   ")).toBeNull();
    expect(profileProblem("legal_name", "ش".repeat(200))).toBeNull();
    expect(profileProblem("legal_name", "ش".repeat(201))).toEqual({ code: "tooLong", max: 200 });
    expect(profileProblem("tax_number", "1".repeat(41))).toEqual({ code: "tooLong", max: 40 });
    expect(profileProblem("commercial_registration", "1".repeat(61))).toEqual({ code: "tooLong", max: 60 });
    expect(profileProblem("address", "ع".repeat(501))).toEqual({ code: "tooLong", max: 500 });
    expect(profileProblem("city", "x".repeat(101))).toEqual({ code: "tooLong", max: 100 });
    expect(profileProblem("legal_name", "a\nb")).toEqual({ code: "control" });
    expect(profileProblem("address", "a\u202Eb")).toEqual({ code: "control" });
    expect(profileProblem("tax_number", "1\u2066")).toEqual({ code: "control" });
    // the line and paragraph separators (U+2028, U+2029) are line breaks too (the server refuses them)
    expect(profileProblem("address", "a\u2028b")).toEqual({ code: "control" });
    expect(profileProblem("legal_name", "a\u2029b")).toEqual({ code: "control" });
    expect(profileProblem("email", "a\u2028@c.example")).toEqual({ code: "control" });
    // an emoji counts as one character, as the server's char_length
    expect(profileProblem("city", "😀".repeat(100))).toBeNull();
    expect(PROFILE_MAX).toMatchObject({ legal_name: 200, name_en: 200, tax_number: 40, commercial_registration: 60, address: 500, city: 100, country: 100 });
  });
  it("phone: the house phone shape; email: one @ and a dot in the domain", () => {
    expect(profileProblem("phone", "+249 912 345 678")).toBeNull();
    expect(profileProblem("phone", "٠٩١٢٣٤٥٦٧٨")).toBeNull(); // Arabic-Indic digits are sent as Latin ones
    for (const bad of ["abc", "12", "0912x", "-0912"]) expect(profileProblem("phone", bad)).toEqual({ code: "phone" });
    expect(profileProblem("email", " info@amal.example ")).toBeNull();
    for (const bad of ["no-at.example", "a@b", "a b@c.d", "a@b@c.d"]) expect(profileProblem("email", bad)).toEqual({ code: "email" });
    expect(profileProblem("email", `${"a".repeat(245)}@x.example`)).toEqual({ code: "email" });
  });
  it("values are sent as the server stores them: trimmed (also a no-break space), Latin digits for the number fields, blank = null", () => {
    expect(cleanValue("legal_name", "  شركة الأمل\u00A0")).toBe("شركة الأمل");
    expect(cleanValue("tax_number", " ٣٠٠١٢٣ ")).toBe("300123");
    expect(cleanValue("commercial_registration", "خ/۱۲۳")).toBe("خ/123");
    expect(cleanValue("address", "الخرطوم ٣")).toBe("الخرطوم ٣"); // an address keeps what was typed
    expect(cleanValue("city", "   ")).toBeNull();
  });
});

describe("the payload: the fields that changed only (a field not sent stays on the server)", () => {
  const stored = storedProfile({ legal_name: "شركة الأمل", tax_number: "300", phone: null, email: 5 as unknown as string });
  it("the stored row as the form shows it (null or not a string = blank)", () => {
    expect(stored).toEqual({ legal_name: "شركة الأمل", name_en: "", tax_number: "300", commercial_registration: "", address: "", city: "", country: "", phone: "", email: "" });
    expect(storedProfile(null).legal_name).toBe("");
  });
  it("nothing changed = {} (whitespace alone is no change); a changed field is sent trimmed; a cleared one is sent null", () => {
    expect(profilePayload(stored, stored)).toEqual({});
    expect(profilePayload({ ...stored, legal_name: " شركة الأمل " }, stored)).toEqual({});
    expect(profilePayload({ ...stored, phone: " 0912345678 ", tax_number: "" }, stored)).toEqual({ phone: "0912345678", tax_number: null });
  });
  it("the server's field errors by field (anything else ignored)", () => {
    expect(serverProfileErrors({ errors: [{ field: "phone", code: "invalid" }, { field: "profile", code: "invalid" }, { field: "x", code: "unknown" }] }))
      .toEqual({ phone: "invalid" });
    expect(serverProfileErrors(undefined)).toEqual({});
    expect(serverProfileErrors({ errors: "x" })).toEqual({});
  });
});

describe("updateCompanyProfileAction", () => {
  it("calls company_profile_update with the company and the fields given", async () => {
    db.rpc.mockResolvedValue({ data: { profile: { tax_number: "300" } }, error: null, status: 200 });
    const res = await updateCompanyProfileAction({ companyId: C, profile: { tax_number: "300", commercial_registration: null } });
    expect(res).toEqual({ ok: true, data: { profile: { tax_number: "300" } }, warnings: [] });
    expect(db.rpc).toHaveBeenCalledWith("company_profile_update", { p_company_id: C, p_profile: { tax_number: "300", commercial_registration: null } });
  });
  it("refuses an empty profile, an unknown key and a bad company id before the session or the RPC", async () => {
    for (const input of [{ companyId: C, profile: {} }, { companyId: C, profile: { name: "x" } }, { companyId: "x", profile: { tax_number: "1" } }]) {
      expect(await updateCompanyProfileAction(input as never)).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    }
    expect(db.rpc).not.toHaveBeenCalled();
    expect(companyProfileSchema.safeParse({ companyId: C, profile: { email: null } }).success).toBe(true);
  });
  it("without a session: NOT_AUTHENTICATED, no RPC", async () => {
    db.getClaims.mockResolvedValue({ data: null, error: null });
    expect(await updateCompanyProfileAction({ companyId: C, profile: { tax_number: "1" } })).toMatchObject({ ok: false, code: "NOT_AUTHENTICATED" });
    expect(db.rpc).not.toHaveBeenCalled();
  });
  it("the server's refusals come back as codes with their detail (read-only company, a field error)", async () => {
    db.rpc.mockResolvedValue({ data: null, error: { code: "P0001", message: "SUBSCRIPTION_READ_ONLY", details: null }, status: 400 });
    expect(await updateCompanyProfileAction({ companyId: C, profile: { tax_number: "1" } })).toMatchObject({ ok: false, code: "SUBSCRIPTION_READ_ONLY" });
    db.rpc.mockResolvedValue({ data: null, error: { code: "P0001", message: "VALIDATION_FAILED", details: '{"errors":[{"field":"phone","code":"invalid"}]}' }, status: 400 });
    expect(await updateCompanyProfileAction({ companyId: C, profile: { phone: "x" } }))
      .toEqual({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "phone", code: "invalid" }] } });
  });
});

describe("the repository's reads", () => {
  it("companyProfile: the nine columns and settings->tax_enabled; absent or not a string = null", async () => {
    db.select.mockResolvedValue({ data: { legal_name: "شركة", tax_number: null, phone: 5, tax_enabled: true }, error: null });
    const r = await platformRepo.companyProfile(C);
    expect(db.columns).toHaveBeenCalledWith("legal_name,name_en,tax_number,commercial_registration,address,city,country,phone,email,tax_enabled:settings->tax_enabled");
    expect(r.taxEnabled).toBe(true);
    expect(r.profile).toEqual({ legal_name: "شركة", name_en: null, tax_number: null, commercial_registration: null, address: null, city: null, country: null, phone: null, email: null });
  });
  it("companyProfile: a failed read throws (the route's error boundary), as the other settings reads", async () => {
    const err = vi.spyOn(console, "error").mockImplementation(() => {});
    db.select.mockResolvedValue({ data: null, error: { code: "42501" } });
    await expect(platformRepo.companyProfile(C)).rejects.toThrow("read failed");
    err.mockRestore();
  });
  it("companyProfileNotice: taxes on and no tax number = true; a failed read is a hint that says nothing (false, no throw)", async () => {
    db.select.mockResolvedValue({ data: { tax_number: null, tax_enabled: true }, error: null });
    expect(await platformRepo.companyProfileNotice(C)).toBe(true);
    db.select.mockResolvedValue({ data: { tax_number: "300", tax_enabled: true }, error: null });
    expect(await platformRepo.companyProfileNotice(C)).toBe(false);
    db.select.mockResolvedValue({ data: { tax_number: null, tax_enabled: false }, error: null });
    expect(await platformRepo.companyProfileNotice(C)).toBe(false);
    const err = vi.spyOn(console, "error").mockImplementation(() => {});
    db.select.mockResolvedValue({ data: null, error: { code: "42703" } }); // e.g. the app ahead of the migration: column does not exist
    expect(await platformRepo.companyProfileNotice(C)).toBe(false);
    expect(err).toHaveBeenCalledWith("read failed", { what: "company profile notice", code: "42703" });
    err.mockRestore();
  });
});

describe("«أكمل بيانات شركتك»", () => {
  it("only when taxes are on (settings.tax_enabled true) and no tax number is stored", () => {
    expect(profileIncomplete({ tax_enabled: true, tax_number: null })).toBe(true);
    expect(profileIncomplete({ tax_enabled: true, tax_number: "  " })).toBe(true);
    expect(profileIncomplete({ tax_enabled: true })).toBe(true);
    expect(profileIncomplete({ tax_enabled: true, tax_number: "300" })).toBe(false);
    for (const off of [false, null, undefined, "true", 1]) expect(profileIncomplete({ tax_enabled: off, tax_number: null })).toBe(false);
    expect(profileIncomplete(null)).toBe(false);
  });
  it("its fix is the company details page, for settings.manage; it has words in both languages", () => {
    expect(fixHref(C, { id: "companyProfile" }, "/c/x")).toBe(`/${C}/settings/company-profile`); // nothing to come back to (back: false)
    expect(canFix({ can: { settings: true } }, "companyProfile")).toBe(true);
    expect(canFix({ can: { accounts: true } }, "companyProfile")).toBe(false);
    for (const cat of [ar, en]) {
      expect(cat.fix.companyProfile.label).toBeTruthy();
      expect(cat.fix.companyProfile.who).toBeTruthy();
      expect(cat.dashboard.profileIncomplete).toBeTruthy();
    }
  });
});

describe("the settings card «بيانات الشركة»", () => {
  const can = (c: Partial<ShellPermissions>) => c as ShellPermissions;
  it("is offered to settings.manage, first, at /settings/company-profile; not to a member without it", () => {
    const s = settingsSections("c", can({ settings: true }));
    expect(s[0]).toMatchObject({ key: "companyProfile", href: "/c/settings/company-profile", label: "settings.companyProfile.title", desc: "settings.companyProfileDesc" });
    expect(settingsSections("c", can({ members: true, auditView: true })).map((x) => x.key)).not.toContain("companyProfile");
  });
  it("its words exist in both languages, and every label of the page", () => {
    for (const cat of [ar, en]) {
      const p = cat.settings.companyProfile as Record<string, unknown>;
      for (const k of ["title", "intro", "legalName", "nameEn", "taxNumber", "commercialRegistration", "address", "city", "country", "phone", "email", "save", "saved", "taxNeeded"]) {
        expect(p[k], k).toBeTruthy();
      }
      expect(cat.settings.companyProfileDesc).toBeTruthy();
      expect(cat.pos.receipt.taxNumber && cat.pos.receipt.commercialRegistration && cat.share.taxNumber && cat.share.commercialRegistration).toBeTruthy();
    }
  });
});
