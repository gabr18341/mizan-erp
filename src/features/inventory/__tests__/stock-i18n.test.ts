import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";

// Every message the stock document screens ask for exists in both languages. The translators are named by convention in these files:
// tc = inventory.stock.common, ta = .approval, tw = .writeOffs, te = errors, t = the screen's own namespace (one of the four areas).
const DIRS = ["src/features/inventory/components/stock", "src/app/(app)/[companyId]/inventory/transfers", "src/app/(app)/[companyId]/inventory/counts",
  "src/app/(app)/[companyId]/inventory/write-offs", "src/app/(app)/[companyId]/inventory/opening"];
const files = (dir: string): string[] => readdirSync(dir, { withFileTypes: true }).flatMap((e) => (e.isDirectory() ? files(join(dir, e.name)) : /\.tsx?$/.test(e.name) ? [join(dir, e.name)] : []));
const get = (m: unknown, key: string): unknown => key.split(".").reduce<unknown>((o, k) => (o && typeof o === "object" ? (o as Record<string, unknown>)[k] : undefined), m);
const AREAS = ["transfers", "counts", "writeOffs", "opening", "vouchers"];

function keys() {
  const out: { file: string; fn: string; key: string }[] = [];
  for (const file of DIRS.flatMap(files)) {
    const src = readFileSync(file, "utf8");
    for (const m of src.matchAll(/\b(t|tc|ta|tw)\(\s*"([^"`]+)"/g)) out.push({ file, fn: m[1], key: m[2] });
    for (const m of src.matchAll(/\b(t|tc|ta|tw)\(\s*`([^`$]+)\$\{/g)) out.push({ file, fn: m[1], key: `${m[2]}*` });
  }
  return out;
}

describe.each([["ar", ar], ["en", en]])("stock document messages (%s)", (_n, messages) => {
  const s = (messages as { inventory: { stock: Record<string, unknown> } }).inventory.stock;
  it("found the screens' keys", () => expect(keys().length).toBeGreaterThan(150));
  it("has every key, in its namespace", () => {
    const missing: string[] = [];
    for (const { file, fn, key } of keys()) {
      const spaces = fn === "tc" ? ["common"] : fn === "ta" ? ["approval"] : fn === "tw" ? ["writeOffs"] : AREAS;
      const ok = spaces.some((ns) => {
        if (key.endsWith("*")) { const v = get(s[ns], key.slice(0, -2)); return v !== undefined && typeof v === "object"; }
        return typeof get(s[ns], key) === "string";
      });
      if (!ok) missing.push(`${fn}("${key}") in ${file}`);
    }
    expect(missing).toEqual([]);
  });
});
