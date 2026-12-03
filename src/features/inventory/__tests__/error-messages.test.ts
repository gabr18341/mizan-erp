import { describe, expect, it } from "vitest";
import { errorMessage } from "@/lib/actions/error-message";
import { fieldMessage } from "@/lib/actions/error-message";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";

function translator(messages: Record<string, unknown>) {
  const get = (key: string): unknown => key.split(".").reduce<unknown>((o, k) => (o && typeof o === "object" ? (o as Record<string, unknown>)[k] : undefined), messages);
  const t = ((key: string, values?: Record<string, string | number>) => {
    const v = get(key);
    if (typeof v !== "string") throw new Error(`missing message ${key}`);
    return v.replace(/\{(\w+)\}/g, (_, k: string) => String(values?.[k] ?? ""));
  }) as ((key: string, values?: Record<string, string | number>) => string) & { has(key: string): boolean };
  t.has = (key) => typeof get(key) === "string";
  return t;
}

// Every code the catalog screens can receive has a human sentence in both languages (never a raw code, never UNKNOWN).
const IN_USE = [["base_unit_id", "has_moves"], ["track_batches", "has_moves"], ["kind", "has_moves"], ["units", "referenced"],
  ["price_currency", "has_prices"], ["price_currency", "prices_unchanged"], ["price_currency", "has_branch_prices"],
  ["is_active", "has_items"], ["is_active", "has_children"]];
const FIELD_CODES = ["inactive", "not_found", "duplicate", "base_factor", "base_unit_required", "last_default", "default_list", "too_many_barcodes",
  "overflow", "number_format", "invalid_chars", "duplicate_row", "too_many_rows", "too_many_entries", "ambiguous", "no_price_list", "not_in_item",
  "parent_inactive", "cycle", "required", "not_allowed", "unknown", "invalid"];

describe.each([["ar", ar], ["en", en]])("catalog messages (%s)", (_name, messages) => {
  const t = translator(messages.errors as Record<string, unknown>);
  it("every IN_USE reason of the catalog has its own sentence", () => {
    for (const [field, reason] of IN_USE) {
      const msg = errorMessage(t, { ok: false, code: "IN_USE", detail: { field, reason } });
      expect(msg).toBeTruthy();
      expect(msg).not.toBe(t("IN_USE"));
    }
  });
  it("a category's has_children does not read like an account's", () => {
    expect(errorMessage(t, { ok: false, code: "IN_USE", detail: { field: "is_active", reason: "has_children" } })).not.toMatch(/حساب|account/i);
  });
  it("every field code has a message, never the generic fallback for the named ones", () => {
    for (const code of FIELD_CODES) expect(fieldMessage(t, "code", code)).toBeTruthy();
    expect(fieldMessage(t, "units[1].factor", "base_factor")).not.toBe(t("field.invalid"));
    expect(fieldMessage(t, "scale_code", "required")).not.toBe(t("field.required"));
  });
  it("duplicates name what clashed", () => {
    for (const field of ["code", "scale_code", "barcode", "name_ar"]) {
      expect(errorMessage(t, { ok: false, code: "DUPLICATE", detail: { field, barcode: "111" } })).not.toBe(t("DUPLICATE"));
    }
  });
});
