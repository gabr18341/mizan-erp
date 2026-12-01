import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";
import vectors from "../scale-vectors.json";
import { DEFAULT_SCALE_CONFIG, parseScaleBarcode, type ScaleConfig } from "../scale-barcode";

type Case = {
  name: string;
  barcode: string;
  config?: ScaleConfig;
  expected: { scaleCode: string; kind: "weight" | "price"; value: string } | null;
};
const cases = vectors.cases as Case[];

describe("scale barcode shared vectors", () => {
  it("has at least 12 cases and covers the plan's named ones", () => {
    expect(cases.length).toBeGreaterThanOrEqual(12);
    expect(cases.some((c) => c.barcode === "2012345012509" && c.expected?.value === "1.250")).toBe(true);
    expect(cases.some((c) => c.expected?.kind === "price" && c.expected.value === "15.00")).toBe(true);
    expect(cases.some((c) => c.barcode === "2012345012503" && c.expected === null)).toBe(true);
  });

  it("default config equals the vectors' default config", () => {
    expect(DEFAULT_SCALE_CONFIG).toEqual(vectors.defaultConfig);
  });

  for (const c of cases) {
    it(c.name, () => {
      expect(parseScaleBarcode(c.barcode, c.config ?? DEFAULT_SCALE_CONFIG)).toEqual(c.expected);
    });
  }

  it("is embedded verbatim in the pgTAP test (the two suites cannot drift)", () => {
    const sql = readFileSync(
      fileURLToPath(new URL("../../../../supabase/tests/inventory/scale_barcode.test.sql", import.meta.url)),
      "utf8",
    );
    const m = sql.match(/\$vec\$\s*([\s\S]*?)\s*\$vec\$/);
    expect(m).not.toBeNull();
    expect(JSON.parse(m![1])).toEqual(vectors);
  });
});
