import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";

// Every message a purchase screen asks for exists in both languages (a missing key would show the key itself). T005 Task 11.
const ROOTS = ["src/features/purchases/components", "src/app/(app)/[companyId]/purchases", "src/app/(app)/[companyId]/sales/customers/import"];

function files(dir: string): string[] {
  return readdirSync(dir, { withFileTypes: true }).flatMap((e) => (e.isDirectory() ? files(join(dir, e.name)) : /\.tsx$/.test(e.name) ? [join(dir, e.name)] : []));
}
const get = (m: unknown, key: string): unknown => key.split(".").reduce<unknown>((o, k) => (o && typeof o === "object" ? (o as Record<string, unknown>)[k] : undefined), m);

/** Literal keys only: `t("x.y")` with the namespace of `const t = useTranslations("ns")` or of `[t, …] = await Promise.all([getTranslations("ns"), …])`. */
function used(): { file: string; key: string }[] {
  const out: { file: string; key: string }[] = [];
  // a file holds several components, each with its own `t`: every top-level function is read apart
  for (const file of ROOTS.flatMap(files)) for (const src of readFileSync(file, "utf8").split(/\n(?=(?:export )?(?:async )?function )/)) {
    const ns: Record<string, string> = {};
    for (const m of src.matchAll(/const (\w+) = (?:await )?(?:useTranslations|getTranslations)\("([^"]+)"\)/g)) ns[m[1]] = m[2];
    for (const m of src.matchAll(/const \[([\w, ]+)\] = await Promise\.all\(\[([\s\S]*?)\]\);/g)) {
      const names = m[1].split(",").map((s) => s.trim());
      const calls = [...m[2].matchAll(/getTranslations\(("([^"]*)")?\)|[\w.]+\(/g)].map((c) => (c[0].startsWith("getTranslations") ? c[2] ?? "" : null));
      names.forEach((n, i) => { if (typeof calls[i] === "string") ns[n] = calls[i] as string; });
    }
    for (const [v, n] of Object.entries(ns)) {
      for (const m of src.matchAll(new RegExp(`\\b${v}\\(\\s*"([^"]+)"`, "g"))) out.push({ file, key: n ? `${n}.${m[1]}` : m[1] });
    }
  }
  return out;
}

describe.each([["ar", ar], ["en", en]])("purchase messages (%s)", (_name, messages) => {
  it("has every key the purchase screens use", () => {
    const keys = used();
    expect(keys.length).toBeGreaterThan(300);
    const missing = keys.filter(({ key }) => typeof get(messages, key) !== "string").map((u) => `${u.key} (${u.file})`);
    expect(missing).toEqual([]);
  });
  it("has the words of each status, section and source the screens build from data", () => {
    for (const s of ["draft", "posted", "cancelled", "sent", "partly_received", "received", "closed"]) expect(typeof get(messages, `purchases.status.${s}`)).toBe("string");
    for (const k of ["quickBuy", "invoices", "orders", "returns", "claims", "payables", "payments", "suppliers", "reports"]) {
      expect(typeof get(messages, `purchases.hub.${k}`)).toBe("string");
      expect(typeof get(messages, `purchases.hub.${k}Desc`)).toBe("string");
    }
    for (const k of ["day", "supplier", "item", "aging"]) expect(typeof get(messages, `purchases.reports.group.${k}`)).toBe("string");
    for (const k of ["name", "currency", "balance", "not_due", "d0_30", "d31_60", "d61_90", "d90_plus"]) expect(typeof get(messages, `purchases.reports.col.${k}`)).toBe("string");
    for (const k of ["suppliers", "customers"]) for (const g of ["title", "intro", "fileName", "apply", "done", "toList"]) expect(typeof get(messages, `purchases.import.${g}.${k}`)).toBe("string");
  });
  it("names no cost in a client namespace with the words the inventory screens reserve (O5)", () => {
    expect(JSON.stringify(get(messages, "purchases"))).not.toMatch(/متوسط التكلفة|آخر تكلفة|تكلفة الوحدة|Average cost|Last cost|Unit cost/);
  });
});
