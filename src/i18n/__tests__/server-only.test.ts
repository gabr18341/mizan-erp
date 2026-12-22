import { existsSync, readdirSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import ts from "typescript";
import { describe, expect, it } from "vitest";
import ar from "../ar.json";
import { SERVER_ONLY, pageMessages } from "../server-only";

const SRC = fileURLToPath(new URL("../../", import.meta.url));
const files = readdirSync(SRC, { recursive: true, encoding: "utf8" }).filter((f) => /\.tsx?$/.test(f) && !f.includes("__tests__"));
const text = new Map(files.map((f) => [join(SRC, f), readFileSync(join(SRC, f), "utf8")]));
const starts = (f: string, directive: string) => new RegExp(`^(\\s|//.*\\n|/\\*[^]*?\\*/)*["']${directive}["']`).test(text.get(f)!);

/** The files a file loads: imports and re-exports that are not types only, and import(). */
function loads(f: string): string[] {
  const found = [...text.get(f)!.matchAll(/^(?:import|export)\s+(?!type\b)[^;"']*?from\s+["']([^"']+)["']|^import\s+["']([^"']+)["']|\bimport\(\s*["']([^"']+)["']\s*\)/gm)].map((m) => m[1] ?? m[2] ?? m[3]);
  return found.flatMap((spec) => {
    const base = spec.startsWith("@/") ? join(SRC, spec.slice(2)) : spec.startsWith(".") ? join(dirname(f), spec) : null;
    const hit = base && [`${base}.ts`, `${base}.tsx`, join(base, "index.ts"), join(base, "index.tsx"), base].find((x) => text.has(x));
    return hit ? [hit] : [];
  });
}
/** Every file the browser may run: the "use client" ones and all they load, up to the server actions. */
const client = new Set<string>();
const visit = (f: string) => { if (client.has(f) || starts(f, "use server")) return; client.add(f); loads(f).forEach(visit); };
[...text.keys()].filter((f) => starts(f, "use client")).forEach(visit);

const keysUnder = (path: string): string[] => {
  const all = (o: object, at: string): string[] => Object.entries(o).flatMap(([k, v]) => (typeof v === "string" ? [`${at}.${k}`] : all(v as object, `${at}.${k}`)));
  return all(path.split(".").reduce<unknown>((o, k) => (o as Record<string, unknown>)?.[k], ar) as object, path);
};
const parse = (f: string, code: string) => ts.createSourceFile(f, code, ts.ScriptTarget.Latest, true, f.endsWith("x") ? ts.ScriptKind.TSX : ts.ScriptKind.TS);
const each = (n: ts.Node, see: (n: ts.Node) => void) => { see(n); ts.forEachChild(n, (c) => each(c, see)); };
const literal = (t: string) => t.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");

/**
 * What the code puts together while it runs and starts with a namespace: a template (`settings.${key}.title`) or "settings." + key, as a
 * pattern of the keys it can give.
 */
type Built = { written: string; gives: RegExp };
const read = new Map<string, Built[]>(); // each file is parsed once
function builtKeys(f: string, code: string): Built[] {
  const seen = read.get(code);
  if (seen) return seen;
  const out: Built[] = [];
  read.set(code, out);
  each(parse(f, code), (n) => {
    if (ts.isTemplateExpression(n) && /^\w+\./.test(n.head.text)) {
      out.push({ written: n.getText(), gives: new RegExp(`^${[n.head.text, ...n.templateSpans.map((x) => x.literal.text)].map(literal).join("[\\w.]*")}$`) });
    }
    if (ts.isBinaryExpression(n) && n.operatorToken.kind === ts.SyntaxKind.PlusToken && ts.isStringLiteralLike(n.left) && /^\w+\./.test(n.left.text)) {
      out.push({ written: n.getText(), gives: new RegExp(`^${literal(n.left.text)}`) });
    }
  });
  return out;
}

/** The keys a translator of everything is given by value (`t(a.label)`): nothing here can read them, so each has a test of its own. */
function givenByValue(f: string, code: string): string[] {
  const out: string[] = [];
  if (!/useTranslations\(\s*\)/.test(code)) return out;
  const whole = new Set<string>();
  const readable = (n: ts.Expression) => ts.isStringLiteralLike(n) || (ts.isTemplateExpression(n) && /^\w+\./.test(n.head.text));
  const source = parse(f, code);
  each(source, (n) => { if (ts.isVariableDeclaration(n) && n.initializer?.getText() === "useTranslations()") whole.add(n.name.getText()); });
  each(source, (n) => {
    if (!ts.isIdentifier(n) || !whole.has(n.text)) return;
    const up = n.parent;
    if (ts.isVariableDeclaration(up) && up.name === n) return;
    if (ts.isPropertyAccessExpression(up) && up.name === n) return;
    if (ts.isCallExpression(up) && up.expression === n) { if (!readable(up.arguments[0])) out.push(up.arguments[0].getText()); return; }
    out.push(up.getText().slice(0, 60)); // handed on, or t.has(…), t.rich(…)
  });
  return [...new Set(out)];
}

/** Does this code ask for `path`: its namespace, one above it or under it; a key under it, written or put together? */
function asks(f: string, path: string, given = text.get(f)!): boolean {
  const code = given.replace(/\/\*[^]*?\*\/|\/\/.*$/gm, "");
  for (const [, , ns] of code.matchAll(/useTranslations\(\s*(["'`])([^"'`]*)\1/g)) if (ns === path || path.startsWith(`${ns}.`) || ns.startsWith(`${path}.`)) return true;
  const keys = keysUnder(path);
  if (builtKeys(f, given).some((b) => keys.some((k) => b.gives.test(k)))) return true;
  // a file with translators of its own namespaces says keys under them; labels as data (nav/sections.ts) are read by a translator of everything
  if (/useTranslations\(\s*["'`]/.test(code) && !/useTranslations\(\s*\)/.test(code)) return false;
  return new RegExp(`["'\`]${path.replaceAll(".", "\\.")}\\.[\\w$]`).test(code);
}

describe("the texts that stay on the server", () => {
  it("the client files are found, and what one asks for is seen", () => {
    expect(client.size).toBeGreaterThan(300);
    expect(existsSync(join(SRC, "components/AppShell.tsx")) && client.has(join(SRC, "components/AppShell.tsx"))).toBe(true);
    for (const known of ["sales", "purchases.hub", "shell", "errors", "hr.run"]) expect([...client].some((f) => asks(f, known)), known).toBe(true);
  });
  it.each(SERVER_ONLY)("%s: no client file asks for it, and it is in the catalogue", (path) => {
    expect([...client].filter((f) => asks(f, path)).map((f) => f.slice(SRC.length))).toEqual([]);
    expect(path.split(".").reduce<unknown>((o, k) => (o as Record<string, unknown>)?.[k], ar)).toBeTypeOf("object");
  });
  it("a key put together while the code runs is seen: the menu's labels, whatever the form", () => {
    const menu = "export const s = (key: string) => ({ label: `settings.${key}.title` });";
    expect(asks("m.ts", "settings.audit", menu)).toBe(true);
    expect(asks("m.ts", "settings.audit", 'const k = "settings." + key + ".title";')).toBe(true);
    expect(asks("m.ts", "settings.audit", "const k = `settings.${a ? `${b}` : c}.title`;")).toBe(true);
    expect(asks("m.ts", "settings.audit", "const k = `settings.${key}Desc`;")).toBe(false);
    expect(asks(join(SRC, "lib/nav/sections.ts"), "settings.audit")).toBe(true); // why settings.audit is not in the list
  });
  it("the keys a translator of everything is given by value are these; a new one needs a test like theirs before it is added here", () => {
    const found = [...client].flatMap((f) => givenByValue(f, text.get(f)!).map((k) => `${f.slice(SRC.length)}: ${k}`));
    expect(found.sort()).toEqual([
      "components/AppShell.tsx: a.label", // navAreas: src/lib/nav/__tests__/sections.test.ts, every label against the page's catalogue
      "components/AppShell.tsx: banner.key", // bannerFor, in the same file: whole keys written there, read by the check above
      "components/AppShell.tsx: s.label", // navAreas
      "components/ui/PageTrail.tsx: c.label", // navTrail: the same test
    ]);
  });
  it("a translator is always made with a namespace written in place, or none", () => {
    for (const f of client) for (const [, given] of text.get(f)!.matchAll(/useTranslations\(([^)]*)\)/g)) expect(given.trim(), f).toMatch(/^(["'][\w.]+["'])?$/);
  });
  it("the page's catalogue is the rest, whole; the shared one is not changed", () => {
    const before = JSON.stringify(ar);
    const page = pageMessages(ar);
    expect(page).not.toHaveProperty("share");
    expect(page.sales).not.toHaveProperty("reports");
    expect(page.sales.share).toEqual(ar.sales.share);
    expect(page.errors).toBe(ar.errors);
    expect(JSON.stringify(ar)).toBe(before);
  });
});
