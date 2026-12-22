import fs from "node:fs";
import path from "node:path";
import ts from "typescript";
import { describe, expect, it } from "vitest";

// T007c round 4: a server component called a hook of a "use client" module. Build, types, lint and every test passed, the page answered 200,
// and the trial balance crashed for every company. A server component may RENDER what such a module exports, never CALL it. So whatever file
// calls a function imported from a "use client" module (a hook or any other) must be one itself.
type Files = Map<string, string>;
const isClient = (text: string) => /^(?:\s|\/\/.*|\/\*[\s\S]*?\*\/)*["']use client["']/.test(text);

function resolve(files: Files, from: string, spec: string): string | null {
  const base = spec.startsWith("@/") ? `src/${spec.slice(2)}` : spec.startsWith(".") ? path.posix.join(path.posix.dirname(from), spec) : null;
  return base === null ? null : [base, `${base}.ts`, `${base}.tsx`, `${base}/index.ts`, `${base}/index.tsx`].find((f) => files.has(f)) ?? null;
}

/** `file:line name()` of every call, outside a "use client" file, of something a "use client" module exports. */
function calledFromServer(files: Files): string[] {
  const out: string[] = [];
  for (const [file, text] of files) {
    if (isClient(text)) continue;
    const ast = ts.createSourceFile(file, text, ts.ScriptTarget.Latest, true, ts.ScriptKind.TSX);
    const client = new Set<string>();
    for (const s of ast.statements) {
      if (!ts.isImportDeclaration(s) || !s.importClause || s.importClause.isTypeOnly) continue;
      const target = resolve(files, file, (s.moduleSpecifier as ts.StringLiteral).text);
      if (!target || !isClient(files.get(target)!)) continue;
      if (s.importClause.name) client.add(s.importClause.name.text);
      const b = s.importClause.namedBindings;
      if (b && ts.isNamespaceImport(b)) client.add(b.name.text);
      else if (b) for (const e of b.elements) if (!e.isTypeOnly) client.add(e.name.text);
    }
    if (client.size === 0) continue;
    const visit = (n: ts.Node): void => {
      if (ts.isCallExpression(n)) {
        const root = ts.isPropertyAccessExpression(n.expression) ? n.expression.expression : n.expression;
        if (ts.isIdentifier(root) && client.has(root.text)) out.push(`${file}:${ast.getLineAndCharacterOfPosition(n.getStart()).line + 1} ${n.expression.getText()}()`);
      }
      ts.forEachChild(n, visit);
    };
    visit(ast);
  }
  return out;
}

const all: Files = new Map((fs.readdirSync("src", { recursive: true }) as string[]).filter((f) => /\.tsx?$/.test(f) && !f.includes("__tests__"))
  .map((f) => path.posix.join("src", f)).map((f) => [f, fs.readFileSync(f, "utf8")]));

describe("what a \"use client\" module exports is called in \"use client\" files only", () => {
  it("nowhere in src", () => {
    for (const hook of ["useKeepBranch", "usePlace", "useSettledChoice"]) expect(isClient(all.get(`src/lib/hooks/${hook}.ts`)!), hook).toBe(true);
    expect(calledFromServer(all)).toEqual([]);
  });
  it("the scan sees the call that crashed the reports, a default and a renamed import; rendering a client component is fine", () => {
    const hook = "\"use client\";\nexport function useKeepBranch() {}\nexport default function f() {}\nexport const Link = () => null;";
    const run = (text: string) => calledFromServer(new Map([["src/lib/h.ts", hook], ["src/x.tsx", text]]));
    expect(run("import { useKeepBranch } from \"@/lib/h\";\nexport function W() { const k = useKeepBranch(); }")).toEqual(["src/x.tsx:2 useKeepBranch()"]);
    expect(run("import f, { useKeepBranch as k } from \"./lib/h\";\nexport const W = () => { f(); k(); };")).toHaveLength(2);
    expect(run("import { Link } from \"@/lib/h\";\nexport const W = () => <Link />;")).toEqual([]);
    expect(run("// a note first\n\"use client\";\nimport { useKeepBranch } from \"@/lib/h\";\nexport function W() { useKeepBranch(); }")).toEqual([]);
  });
});
