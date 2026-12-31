import { createHash } from "node:crypto";
import { readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { compareSpecificity as cmp, cssRules, siblingEscapes, specificity, stripComments, withoutFunctional } from "./css-rules";

const css = readFileSync("src/styles/app.css", "utf8");
const MARKER = "/* ---------- Inventory catalog (T003 Task 9a) ----------";
const sha = (s: string) => createHash("sha256").update(s).digest("hex");

describe("app.css does not restyle the existing screens' fields (m-7)", () => {
  it("has no global invalid rule on .mz-field__input", () => {
    expect(css).not.toMatch(/\.mz-field__input\[aria-invalid/);
  });
  it("marks an invalid price cell only through the shared cell input", () => {
    expect(css).toMatch(/\.mz-price-input\[aria-invalid="true"\]/);
  });
});

// The finished (accounting, platform) screens are styled by tokens.css, components.css and app.css above the 9a marker. Those bytes are
// pinned to what main ships, so a rule cannot be slipped in above the marker or into components.css without failing here (m3-4).
describe("the styles of the finished screens are byte-for-byte those of main (m3-4)", () => {
  it("app.css above the 9a marker", () => {
    const at = css.indexOf(MARKER);
    expect(at).toBeGreaterThan(0);
    expect(sha(css.slice(0, at))).toBe("c9969c29ccc9f7be06938ef141f49091a790d488c07945ff3f5ad6aad4ade36e");
  });
  it("components.css", () => {
    expect(sha(readFileSync("src/styles/components.css", "utf8"))).toBe("98ca2ca2a1694ff475666d743ef5a3f65870b2fc7c787f1c23c6b2666f70ed3c");
  });
  it("globals.css (m4-6)", () => {
    expect(sha(readFileSync("src/app/globals.css", "utf8"))).toBe("9f8b4ad1a702ea67ec05da9c168f90841de537c95c4cd000de7abb28bfc18ac9");
  });
  // re-pinned when --radius-sm/md/lg went to 0 (square edges, the product rule; src/styles/__tests__/radius.test.ts)
  it("tokens.css", () => {
    expect(sha(readFileSync("src/styles/tokens.css", "utf8"))).toBe("a00e28fb6e818888948ae2406da92965ea97e659dc48199500f7742e37db46cc");
  });
});

describe("the date field's native input follows the reading direction (I2)", () => {
  it("is placed with inset-inline-end, never a physical right/left, so it covers the calendar button in Arabic and English alike", () => {
    const rule = css.match(/\.mz-date__native \{([^}]*)\}/);
    expect(rule).not.toBeNull();
    expect(rule![1]).toMatch(/inset-inline-end:\s*0/);
    expect(rule![1]).not.toMatch(/(^|[;\s])(right|left)\s*:/);
  });
  it("a physical right/left offset stays only on the password toggle, which sits on the right in both languages by decision", () => {
    const physical = [...css.matchAll(/([^{}]+)\{[^}]*(?:^|[;\s])(?:right|left)\s*:[^}]*\}/g)].map((m) => m[1].trim().split("\n").pop()!.trim());
    expect(physical.filter((s) => /mz-date/.test(s))).toEqual([]);
  });
});

describe("CSS added by this branch cannot reach finished screens (R2-1, m3-4)", () => {
  const added = cssRules(css.slice(css.indexOf(MARKER)));
  const selectors = added.flatMap((r) => r.selectors.map((s) => ({ s, media: r.media })));
  // classes only the new shared components render
  const NEW = /\.(mz-invitation[\w-]*|mz-code-input|mz-people|mz-person[\w-]*|mz-table--cards|mz-table--edit|mz-col--(?:s|m|l|xl|date)|mz-col-mobile|mz-table__[\w-]+|mz-chips?|mz-unit-box|mz-pair|mz-results|mz-tree-row|mz-price-input|mz-file-native|is-bad|is-disabled|mz-cell-bad|mz-label[\w-]*|mz-fieldset|mz-banner--success|mz-switch[\w-]*|mz-cell-check|mz-combo[\w-]*|mz-thumb[\w-]*|mz-select[\w-]*|mz-dialog[\w-]*|mz-drop[\w-]*|mz-qty[\w-]*|mz-date[\w-]*|mz-tabs[\w-]*|mz-doc-head[\w-]*|mz-timeline[\w-]*|mz-live|mz-print-only|mz-paper[\w-]*|mz-pos[\w-]*|mz-kpis?[\w-]*|mz-spinner[\w-]*|mz-navcards?[\w-]*|mz-facts?[\w-]*|mz-skel[\w-]*|mz-balance[\w-]*|mz-icon--[\w-]+|mz-dl[\w-]*|mz-app[\w-]*|mz-sidebar[\w-]*|mz-mobilebar[\w-]*|mz-menu[\w-]*|mz-banner--timed|mz-banner__(?:close|timer)|mz-logo--side|mz-auth[\w-]*|mz-password[\w-]*|mz-trail[\w-]*|mz-notfound[\w-]*|mz-roll[\w-]*|mz-bell[\w-]*|mz-topbar[\w-]*|mz-column|mz-alerts[\w-]*|mz-chart[\w-]*|mz-dash-[\w-]+|mz-pd[\w-]*|mz-notes?[\w-]*|mz-field-error|mz-contents|mz-oplog[\w-]*|mz-(?:more|filterlinks|due|disclosure)(?:__[\w-]+)?)(?![\w-])/;
  // the print scopes: a class that only the labels page (C3-1), a report page (9c) or a printed document (unified printing) puts on <html> while it is shown
  const PRINT_SCOPE = /^html\.mz-print-(?:labels|report|doc)(?![\w-])/;

  it("found the added region, comments included", () => {
    expect(selectors.length).toBeGreaterThan(40);
  });
  it("a comment in front of a rule does not hide it from the check", () => {
    expect(cssRules("/* totals */ td { color: red }")[0].selectors).toEqual(["td"]);
    expect(stripComments("a/* x */b")).toBe("ab");
  });
  it("every selector names a new component class (itself or an ancestor, never only inside :not/:is/:where/:has), or is under the labels print scope", () => {
    const bad = selectors.filter(({ s }) => !PRINT_SCOPE.test(s) && !NEW.test(withoutFunctional(s)));
    expect(bad).toEqual([]);
  });
  it("rules inside @supports, @layer and @container are read like any other (m4-6)", () => {
    const r = cssRules("@supports (display: grid) { td { color: red } } @layer x { @container (min-width: 1px) { th { color: red } } } @page { margin: 0 }");
    expect(r.map((x) => x.selectors[0])).toEqual(["td", "th"]);
  });
  it("a sibling combinator must lead to a class, so it cannot reach the rest of the page (m4-6)", () => {
    expect(siblingEscapes(".mz-chip ~ *")).toBe(true);
    expect(siblingEscapes(".mz-chip + td")).toBe(true);
    expect(siblingEscapes(".mz-file-native:focus-visible + .mz-btn")).toBe(false);
    expect(selectors.filter(({ s }) => siblingEscapes(s))).toEqual([]);
  });
  it("the check refuses the known bypasses", () => {
    const ok = (s: string) => PRINT_SCOPE.test(s) || NEW.test(withoutFunctional(s));
    expect(ok("td:not(.mz-chip)")).toBe(false);
    expect(ok(":is(.mz-chip, td)")).toBe(false);
    expect(ok("td:where(.mz-chip)")).toBe(false);
    expect(ok("body:has(.mz-label-sheet) *")).toBe(false);
    expect(ok("html body *")).toBe(false);
    expect(ok(".mz-duel")).toBe(false);
    expect(ok(".mz-moreover")).toBe(false);
    expect(ok(".mz-more-x")).toBe(false);
    expect(ok(".mz-more__btn")).toBe(true);
    expect(ok(".mz-chip td")).toBe(true); // a td inside a new component only
    expect(ok(".mz-table--cards .mz-table__total")).toBe(true);
    expect(ok("html.mz-print-labels body *")).toBe(true);
  });
  it("the selectors under the print scope only exist in print media", () => {
    expect(selectors.filter(({ s, media }) => PRINT_SCOPE.test(s) && media !== "print")).toEqual([]);
  });
  it("no added rule depends on :has() (browsers without it would drop the rule)", () => {
    expect(selectors.filter(({ s }) => s.includes(":has("))).toEqual([]);
  });
  it("the totals row style applies to the shared table's own footer, never to every tfoot", () => {
    expect(selectors.filter(({ s }) => /(^|\s)tfoot\b/.test(s))).toEqual([]);
  });
});

describe("label printing (C3-1): the sheet is shown, everything else on the page is hidden", () => {
  const print = cssRules(css.slice(css.indexOf(MARKER))).filter((r) => r.media === "print");
  const visibility = (v: string) => print.filter((r) => new RegExp(`visibility:\\s*${v}`).test(r.body)).flatMap((r) => r.selectors);
  it("the hide rule is keyed off the class on <html>, not on :has()", () => {
    expect(visibility("hidden")).toEqual(["html.mz-print-labels body *"]);
  });
  it("the show rule covers the sheet and every descendant, and outranks the hide rule", () => {
    const show = visibility("visible");
    expect(show).toEqual(expect.arrayContaining(["html.mz-print-labels .mz-label-sheet", "html.mz-print-labels .mz-label-sheet *"]));
    const hide = specificity("html.mz-print-labels body *");
    for (const s of show) expect(cmp(specificity(s), hide), `${s} must outrank the hide rule`).toBeGreaterThan(0);
  });
  it("specificity is computed the way browsers do", () => {
    expect(specificity("body:has(.mz-label-sheet) *").join(",")).toBe("0,1,1");
    expect(specificity(".mz-label-sheet *").join(",")).toBe("0,1,0");
    expect(specificity("html.mz-print-labels body *").join(",")).toBe("0,1,2");
    expect(specificity("html.mz-print-labels .mz-label-sheet *").join(",")).toBe("0,2,1");
    expect(specificity(".mz-table tfoot td").join(",")).toBe("0,1,2");
    expect(specificity(".mz-table__foot .mz-table__total td").join(",")).toBe("0,2,1");
  });
});

describe("the shared totals row (m3-1)", () => {
  const rules = cssRules(css.slice(css.indexOf(MARKER)));
  it("th and td of the totals row get one border, set by one rule that outranks the base .mz-table tfoot td / .mz-table th", () => {
    const border = rules.filter((r) => r.media === "" && /border-block-start:/.test(r.body) && r.selectors.some((s) => s.includes("mz-table__total")));
    expect(border).toHaveLength(1);
    const sels = border[0].selectors;
    expect(sels.some((s) => / th$/.test(s)) && sels.some((s) => / td$/.test(s))).toBe(true);
    for (const s of sels) {
      expect(cmp(specificity(s), specificity(".mz-table tfoot td"))).toBeGreaterThan(0);
      expect(cmp(specificity(s), specificity(".mz-table th"))).toBeGreaterThan(0);
    }
  });
  it("on a phone the footer is a full-width block at the same width as the cards", () => {
    const cards = rules.filter((r) => r.media === "(max-width: 1023px)").flatMap((r) => r.selectors);
    expect(cards).toContain(".mz-table--cards .mz-table__foot");
  });
});

describe("the new shared styles exist", () => {
  it.each(["mz-banner--success", "mz-switch", "mz-combo", "mz-table__total", "mz-table__error", "mz-table__foot", "mz-qty", "mz-date", "mz-live"])("%s", (c) => {
    expect(css).toContain(`.${c}`);
  });
});

// I4-1: a <style> rendered by a component stays in the document while Next keeps the page hidden (cacheComponents), so the shared
// components and the feature screens never render one; document-wide styles are added and removed by an effect (usePrintScope).
describe("no component renders a <style> element (I4-1)", () => {
  const files = (dir: string): string[] => readdirSync(dir, { withFileTypes: true }).flatMap((e) => (e.isDirectory() ? files(join(dir, e.name)) : /\.tsx$/.test(e.name) ? [join(dir, e.name)] : []));
  it.each(["src/components/ui", "src/features/inventory"])("%s", (dir) => {
    expect(files(dir).filter((f) => /<style[\s>]/.test(readFileSync(f, "utf8")))).toEqual([]);
  });
});
