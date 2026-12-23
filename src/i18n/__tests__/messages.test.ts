import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { ERROR_CODES } from "@/lib/actions/result";
import ar from "../ar.json";
import en from "../en.json";

const keys = (o: unknown, prefix = ""): string[] =>
  Object.entries(o as Record<string, unknown>).flatMap(([k, v]) =>
    typeof v === "object" && v !== null ? keys(v, `${prefix}${k}.`) : [`${prefix}${k}`],
  );

describe("messages", () => {
  it("ar and en have exactly the same keys", () => {
    expect(keys(en).sort()).toEqual(keys(ar).sort());
  });

  it("every ErrorCode has a human message in both languages", () => {
    for (const code of ERROR_CODES) {
      expect(ar.errors).toHaveProperty(code);
      expect(en.errors).toHaveProperty(code);
    }
  });

  it("merchant error text has no accounting jargon (design system voice)", () => {
    for (const msg of Object.values(ar.errors)) {
      if (typeof msg === "string") expect(msg).not.toMatch(/مدين|دائن|ترحيل/);
    }
  });

  it("has a role name for every invitable role", () => {
    for (const role of ["owner", "branch_manager", "cashier", "storekeeper", "accountant", "external_accountant", "hr"]) {
      expect(ar.roles).toHaveProperty(role);
    }
  });

  it("one wording for one rule: the quantity field's whole-number message is the server's fraction_not_allowed (minor 13)", () => {
    expect(ar.ui.quantity.whole).toBe(ar.errors.field.fraction_not_allowed);
    expect(en.ui.quantity.whole).toBe(en.errors.field.fraction_not_allowed);
  });
});

// JSON.parse keeps the last of two equal keys and says nothing, so an edited string can sit in the file and never be shown.
/** The full paths written twice in one object. */
function repeatedKeys(json: string): string[] {
  const path: { key: string; seen: Set<string> }[] = [];
  const out: string[] = [];
  let key = "";
  for (const m of json.matchAll(/("(?:[^"\\]|\\.)*")(\s*:)?|[{}]/g)) {
    if (m[0] === "{") { path.push({ key, seen: new Set() }); continue; }
    if (m[0] === "}") { path.pop(); continue; }
    if (!m[2]) continue;
    key = JSON.parse(m[1]) as string;
    const here = path[path.length - 1];
    if (here.seen.has(key)) out.push([...path.slice(1).map((p) => p.key), key].join("."));
    here.seen.add(key);
  }
  return out;
}

describe("no key is written twice in one object", () => {
  it("the check sees a repeat, and only within the same object", () => {
    expect(repeatedKeys('{"a":{"x":"1","y":"{x}: 2","x":"3"},"b":{"x":"4"}}')).toEqual(["a.x"]);
  });
  it.each(["ar", "en"])("%s.json", (locale) => {
    expect(repeatedKeys(readFileSync(new URL(`../${locale}.json`, import.meta.url), "utf8"))).toEqual([]);
  });
});

// PR #58 review: two general field texts were overwritten by the request-id messages of the same keys (errors.recorded.unknown / .same)
describe("errors.field: its own texts, not those of errors.recorded", () => {
  it("unknown and same", () => {
    expect([ar.errors.field.unknown, ar.errors.field.same]).toEqual(["هذا الحقل غير معروف", "يجب أن يختلف المخزنان"]);
    expect([en.errors.field.unknown, en.errors.field.same]).toEqual(["This field is not recognised", "The two warehouses must be different"]);
  });
  it("no general field text speaks of an earlier record or waits for its number", () => {
    for (const m of [ar, en]) for (const [k, v] of Object.entries(m.errors.field)) {
      expect(Object.values(m.errors.recorded), k).not.toContain(v);
      expect(typeof v === "string" ? v : "", k).not.toContain("{label}");
    }
  });
});
it("a journal entry a colleague changed: the button that shows it says that what was typed here is lost", () => {
  expect(ar.errors.recorded.theirs).toContain("احذف ما كتبته");
  expect(en.errors.recorded.theirs).toContain("discard what I typed");
});
