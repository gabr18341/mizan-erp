// A small CSS reader for the style tests: comments removed, rules with their selectors and the @media they sit in, the rightmost
// compound of a selector and its specificity. Enough for the flat rules of app.css (no nesting beyond one @media level).

export const stripComments = (css: string): string => css.replace(/\/\*[\s\S]*?\*\//g, "");

export type CssRule = { selectors: string[]; body: string; media: string };

/** Every style rule, with its selectors split on top-level commas and the @media condition it is inside ("" when none, "print" for print). */
export function cssRules(source: string): CssRule[] {
  const css = stripComments(source);
  const out: CssRule[] = [];
  let i = 0;
  const media: string[] = [];
  while (i < css.length) {
    const open = css.indexOf("{", i);
    const close = css.indexOf("}", i);
    if (close !== -1 && (open === -1 || close < open)) { media.pop(); i = close + 1; continue; }
    if (open === -1) break;
    const prelude = css.slice(i, open).trim();
    if (prelude.startsWith("@")) {
      if (prelude.startsWith("@media")) { media.push(prelude.replace(/^@media\s*/, "").trim()); i = open + 1; continue; }
      // any other grouping at-rule (@supports, @layer, @container, @scope, ...) holds style rules: read them too (m4-6); they keep
      // the enclosing @media context
      if (!/^@(page|font-face|keyframes|-webkit-keyframes|property|counter-style|font-feature-values)\b/.test(prelude)) {
        media.push(media[media.length - 1] ?? ""); i = open + 1; continue;
      }
      // a block that holds no selectors (@page, @font-face, @keyframes): skip it whole
      let depth = 1; let j = open + 1;
      while (j < css.length && depth > 0) { if (css[j] === "{") depth++; else if (css[j] === "}") depth--; j++; }
      i = j; continue;
    }
    const end = css.indexOf("}", open);
    out.push({ selectors: splitTop(prelude), body: css.slice(open + 1, end), media: media[media.length - 1] ?? "" });
    i = end + 1;
  }
  return out;
}

function splitTop(selector: string): string[] {
  const parts: string[] = []; let depth = 0; let cur = "";
  for (const ch of selector) {
    if (ch === "(") depth++;
    if (ch === ")") depth--;
    if (ch === "," && depth === 0) { parts.push(cur.trim()); cur = ""; } else cur += ch;
  }
  if (cur.trim()) parts.push(cur.trim());
  return parts.map((p) => p.replace(/\s+/g, " "));
}

/** The selector without the arguments of functional pseudo-classes: "td:not(.x)" -> "td", ":is(.x, td)" -> "". A class inside them
 * does not scope the rule (td:not(.mz-chip) matches every other td on every screen). */
export function withoutFunctional(selector: string): string {
  return selector.replace(/:(?:not|is|where|has|matches)\((?:[^()]|\([^()]*\))*\)/g, "");
}

/**
 * True when a sibling combinator (+ or ~) leads to a compound without a class: ".mz-chip ~ *" or ".mz-chip + td" style whatever
 * happens to follow a component, i.e. the rest of the page (m4-6). ".mz-file-native + .mz-btn" names what it reaches.
 */
export function siblingEscapes(selector: string): boolean {
  const s = withoutFunctional(selector);
  for (const m of s.matchAll(/[~+]\s*([^\s>~+]+)/g)) if (!/\.[\w-]/.test(m[1])) return true;
  return false;
}

/** [ids, classes/attributes/pseudo-classes, types/pseudo-elements]. :is/:not/:has count their argument; :where counts nothing. */
export function specificity(selector: string): [number, number, number] {
  let s = selector;
  const acc: [number, number, number] = [0, 0, 0];
  // functional pseudo-classes: count the argument (single-argument use is all app.css has)
  s = s.replace(/:where\((?:[^()]|\([^()]*\))*\)/g, "");
  s = s.replace(/:(?:is|not|has)\(((?:[^()]|\([^()]*\))*)\)/g, (_m, arg: string) => {
    const inner = specificity(arg);
    acc[0] += inner[0]; acc[1] += inner[1]; acc[2] += inner[2];
    return "";
  });
  acc[0] += (s.match(/#[\w-]+/g) ?? []).length;
  acc[1] += (s.match(/\.[\w-]+/g) ?? []).length + (s.match(/\[[^\]]*\]/g) ?? []).length + (s.match(/(^|[^:]):(?!:)[\w-]+/g) ?? []).length;
  acc[2] += (s.match(/::[\w-]+/g) ?? []).length;
  const types = s.replace(/\[[^\]]*\]/g, "").replace(/[#.:][\w-]+/g, "").match(/[a-zA-Z][\w-]*/g) ?? [];
  acc[2] += types.length;
  return acc;
}

export const compareSpecificity = (a: readonly number[], b: readonly number[]): number => a[0] - b[0] || a[1] - b[1] || a[2] - b[2];
