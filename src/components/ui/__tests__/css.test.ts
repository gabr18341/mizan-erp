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

describe("the new shared styles exist", () => {
  it.each(["mz-banner--success", "mz-switch", "mz-combo", "mz-table__total", "mz-table__error", "mz-qty"])("%s", (c) => {
    expect(css).toContain(`.${c}`);
  });
});
