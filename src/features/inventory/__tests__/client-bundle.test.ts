import { readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

// The item and import routes must not pull decimal.js into the browser (the budget is 200 KB and 9b/9c need the headroom):
// money maths stays on the server, the client only formats strings.
const ROOTS = ["src/features/inventory/components", "src/lib/inventory", "src/lib/hooks/useRequestId.ts", "src/lib/money/parse.ts"];

function files(p: string): string[] {
  try {
    return readdirSync(p, { withFileTypes: true }).flatMap((e) => (e.isDirectory() ? (e.name === "__tests__" ? [] : files(join(p, e.name))) : /\.tsx?$/.test(e.name) ? [join(p, e.name)] : []));
  } catch {
    return [p];
  }
}

describe("browser-side inventory code stays free of decimal.js", () => {
  const all = ROOTS.flatMap(files);
  it("has the files it is meant to check", () => {
    expect(all.some((f) => f.endsWith("item-form-model.ts"))).toBe(true);
    expect(all.some((f) => f.endsWith("useRequestId.ts"))).toBe(true);
    expect(all.some((f) => f.endsWith("money/parse.ts"))).toBe(true);
  });
  it.each(all)("%s", (f) => {
    const src = readFileSync(f, "utf8");
    expect(src).not.toMatch(/from "decimal\.js"/);
    expect(src).not.toMatch(/from "@\/lib\/money"/);
    expect(src).not.toMatch(/accounting\/components\/(request-id|format"|format\.)/);
  });
});

// The new-sale page (T004 Task 9) is the heaviest merchant page: its browser code loads neither zod nor decimal.js.
describe("the sale form's browser code stays free of zod and decimal.js", () => {
  const SALE = ["src/features/sales/components/SaleForm.tsx", "src/features/sales/components/sale-model.ts", "src/features/sales/components/format.ts", "src/features/sales/attachment.ts", "src/lib/money/decimal-sum.ts", "src/lib/money/decimal-text.ts"];
  it.each(SALE)("%s", (f) => {
    const src = readFileSync(f, "utf8");
    expect(src).not.toMatch(/from "decimal\.js"/);
    expect(src).not.toMatch(/from "@\/lib\/money"/);
    expect(src).not.toMatch(/from "zod"/);
    expect(src).not.toMatch(/from "\.\.?\/schemas"/);
  });
});
