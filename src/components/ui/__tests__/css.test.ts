import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const css = readFileSync("src/styles/app.css", "utf8");

describe("app.css does not restyle the existing screens' fields (m-7)", () => {
  it("has no global invalid rule on .mz-field__input", () => {
    expect(css).not.toMatch(/\.mz-field__input\[aria-invalid/);
  });
  it("marks an invalid price cell only through the shared cell input", () => {
    expect(css).toMatch(/\.mz-price-input\[aria-invalid="true"\]/);
  });
});

describe("CSS added by this branch cannot reach finished screens (R2-1)", () => {
  const marker = css.indexOf("/* ---------- Inventory catalog (T003 Task 9a) ----------");
  const added = css.slice(marker);
  // every selector of the rules this branch added must name at least one class that only the new components use
  const NEW = /\.(mz-table--cards|mz-chips|mz-chip|mz-unit-box|mz-results|mz-tree-row|mz-price-input|mz-file-native|is-bad|is-disabled|mz-cell-bad|mz-label[\w-]*|mz-fieldset|mz-banner--success|mz-table__[\w-]+|mz-switch[\w-]*|mz-cell-check|mz-combo[\w-]*|mz-qty[\w-]*)\b/;
  const selectors = [...added.matchAll(/([^{}]+)\{/g)].map((m) => m[1].trim()).filter((x) => x && !x.startsWith("@") && !x.startsWith("/*")).flatMap((x) => x.split(","));
  it("found the added region", () => {
    expect(marker).toBeGreaterThan(0);
    expect(selectors.length).toBeGreaterThan(40);
  });
  it("no selector is global or bare (every one names a class of the new components)", () => {
    expect(selectors.map((x) => x.trim()).filter((x) => !NEW.test(x))).toEqual([]);
  });
  it("the totals row style applies to the shared table's own row only, never to every tfoot", () => {
    expect(css).not.toMatch(/\.mz-table\s+tfoot/);
    expect(css).not.toMatch(/\.mz-table--cards\s+tfoot/);
  });
  it("the print rule hides the page only when a label sheet is on it (accounting prints must not go blank)", () => {
    expect(css).not.toMatch(/@media print\s*\{\s*body \*/);
    expect(css).toMatch(/body:has\(\.mz-label-sheet\) \*/);
  });
});

describe("the new shared styles exist", () => {
  it.each(["mz-banner--success", "mz-switch", "mz-combo", "mz-table__total", "mz-table__error", "mz-qty"])("%s", (c) => {
    expect(css).toContain(`.${c}`);
  });
});
