import { readdirSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";
import ts from "typescript";
import { expect, it } from "vitest";
import ar from "../ar.json";
import en from "../en.json";

// A sentence asked for in the wrong namespace shows its key to the user, and the component tests cannot see it: they answer every key. Here each
// key written in the code (also either side of a condition) is looked up in both languages. Keys that are put together are not checked.
const files = (dir: string): string[] => readdirSync(dir).flatMap((f) => {
  const p = join(dir, f);
  return statSync(p).isDirectory() ? (f === "__tests__" ? [] : files(p)) : /\.tsx?$/.test(f) ? [p] : [];
});
const holds = (messages: unknown, key: string) => typeof key.split(".").reduce<unknown>((o, k) => (o as Record<string, unknown> | undefined)?.[k], messages) === "string";
const literals = (e: ts.Expression | undefined): string[] => !e ? []
  : ts.isStringLiteralLike(e) ? [e.text]
  : ts.isConditionalExpression(e) ? [...literals(e.whenTrue), ...literals(e.whenFalse)]
  : ts.isParenthesizedExpression(e) ? literals(e.expression) : [];

function missing(name: string, code: string): { asked: number; unknown: string[] } {
  const source = ts.createSourceFile(name, code, ts.ScriptTarget.Latest, true, ts.ScriptKind.TSX);
  const unknown: string[] = [];
  let asked = 0;
  // the namespace each translator name has in this function (null: not known)
  const scope = (fn: ts.Node, outer: Map<string, string | null>) => {
    const names = new Map(outer);
    const visit = (n: ts.Node): void => {
      if (n !== fn && ts.isFunctionLike(n)) return scope(n, names);
      if (ts.isVariableDeclaration(n) && ts.isIdentifier(n.name) && n.initializer) {
        const from = ts.isAwaitExpression(n.initializer) ? n.initializer.expression : n.initializer;
        if (ts.isCallExpression(from) && /^(useTranslations|getTranslations)$/.test(from.expression.getText(source))) {
          const ns = from.arguments[0];
          names.set(n.name.text, !ns ? "" : ts.isStringLiteralLike(ns) ? ns.text : null);
        } else if (names.has(n.name.text)) names.set(n.name.text, null);
      }
      if (ts.isCallExpression(n)) {
        const f = ts.isPropertyAccessExpression(n.expression) && n.expression.name.text === "rich" ? n.expression.expression : n.expression;
        const ns = ts.isIdentifier(f) ? names.get(f.text) : undefined;
        if (ns !== undefined && ns !== null) for (const k of literals(n.arguments[0])) {
          asked++;
          const key = ns ? `${ns}.${k}` : k;
          if (!holds(ar, key) || !holds(en, key)) unknown.push(key);
        }
      }
      ts.forEachChild(n, visit);
    };
    visit(fn);
  };
  scope(source, new Map());
  return { asked, unknown };
}

// Missing before this test was written; to be worded by whoever takes the item search next. Only ever remove.
const KNOWN = ["inventory.lookup.scaleWeight", "inventory.lookup.scalePrice"];

it("finds a key of another namespace", () => {
  expect(missing("x.tsx", 'function A() { const t = useTranslations("common.notes"); return t(1 ? "close" : "nothing"); }')).toEqual({ asked: 2, unknown: ["common.notes.nothing"] });
});

it("every key written in the code is in both languages", () => {
  const all = files("src").map((f) => missing(f, readFileSync(f, "utf8")));
  expect(all.reduce((n, r) => n + r.asked, 0)).toBeGreaterThan(4000);
  expect(all.flatMap((r) => r.unknown).filter((k) => !KNOWN.includes(k))).toEqual([]);
}, 60_000);
