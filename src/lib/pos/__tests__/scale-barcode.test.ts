import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";
import vectors from "../scale-vectors.json";
import { DEFAULT_SCALE_CONFIG, parseScaleBarcode, scaleConfigFromSettings, type ScaleConfig } from "../scale-barcode";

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

// E3-I3: the device reads the STORED setting (snake_case, TRD 03) as scale_barcode_parse does; every vector, its config written as
// the company stores it, gives the same answer through scaleConfigFromSettings.
describe("scale barcode vectors through the stored snake_case setting", () => {
  const stored = (c: ScaleConfig) => ({ prefixes: c.prefixes, item_code_length: c.itemCodeLength, value_kind: c.valueKind, decimals: c.decimals });
  for (const c of cases) {
    it(`stored: ${c.name}`, () => {
      const cfg = scaleConfigFromSettings(c.config ? stored(c.config) : undefined);
      expect(cfg === null ? null : parseScaleBarcode(c.barcode, cfg)).toEqual(c.expected);
    });
  }

  it("defaults and refusals of scale_barcode_parse", () => {
    expect(scaleConfigFromSettings(null)).toEqual(DEFAULT_SCALE_CONFIG);
    expect(scaleConfigFromSettings({ value_kind: "price" })).toEqual({ ...DEFAULT_SCALE_CONFIG, valueKind: "price", decimals: 2 });
    expect(scaleConfigFromSettings({ item_code_length: 6 })).toEqual({ ...DEFAULT_SCALE_CONFIG, itemCodeLength: 6 });
    // the camelCase keys of the device type are not the stored setting: ignored, as the server ignores them
    expect(scaleConfigFromSettings({ itemCodeLength: 6, valueKind: "price" })).toEqual(DEFAULT_SCALE_CONFIG);
    expect(scaleConfigFromSettings({ item_code_length: "5" })).toBeNull();
    expect(scaleConfigFromSettings({ item_code_length: 5.5 })).toBeNull();
    expect(scaleConfigFromSettings({ decimals: null })).toBeNull();
    expect(scaleConfigFromSettings({ prefixes: [] })).toBeNull();
    expect(scaleConfigFromSettings({ value_kind: "volume" })).toBeNull();
    expect(scaleConfigFromSettings({ decimals: 6 })).toBeNull();
  });
});
