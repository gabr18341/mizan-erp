import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";

// Every message a catalog component or page asks for exists in both languages (a missing key would show the key itself).
const ROOTS = ["src/features/inventory/components", "src/app/(app)/[companyId]/inventory"];

function files(dir: string): string[] {
  return readdirSync(dir, { withFileTypes: true }).flatMap((e) => (e.isDirectory() ? files(join(dir, e.name)) : /\.tsx$/.test(e.name) ? [join(dir, e.name)] : []));
}
const get = (m: unknown, key: string): unknown => key.split(".").reduce<unknown>((o, k) => (o && typeof o === "object" ? (o as Record<string, unknown>)[k] : undefined), m);

function used(): { file: string; key: string }[] {
  const out: { file: string; key: string }[] = [];
  // the stock document files (T003 9b) use several namespaces per file: stock-i18n.test.ts checks them
  for (const file of ROOTS.flatMap(files).filter((f) => !/[\\/](stock|transfers|counts|write-offs|opening)[\\/]/.test(f))) {
    const src = readFileSync(file, "utf8");
    const ns: Record<string, string> = {};
    for (const m of src.matchAll(/const (\w+) = (?:await )?(?:useTranslations|getTranslations)\("([^"]+)"\)/g)) ns[m[1]] = m[2];
    for (const [v, n] of Object.entries(ns)) {
      for (const m of src.matchAll(new RegExp(`\\b${v}\\(\\s*"([^"]+)"`, "g"))) out.push({ file, key: `${n}.${m[1]}` });
    }
  }
  return out;
}

describe.each([["ar", ar], ["en", en]])("inventory messages (%s)", (_name, messages) => {
  it("has every key the components use", () => {
    const missing = used().filter(({ key }) => typeof get(messages, key) !== "string").map((u) => `${u.key} (${u.file})`);
    expect(missing).toEqual([]);
  });
  it("keeps the cost sentences out of the client namespaces", () => {
    const text = JSON.stringify({ ...messages, inventoryCost: undefined });
    expect(text).not.toMatch(/متوسط التكلفة|آخر تكلفة|تكلفة الوحدة|Average cost|Last cost|Unit cost/);
  });
});
