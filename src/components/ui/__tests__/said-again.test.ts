import { readdirSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";
import ts from "typescript";
import { expect, it } from "vitest";

// Ruling 1 of fix round 1 (T014-2): a failure is said EVERY time. React does not draw a state again that is set to the same sentence, so what a
// screen refuses is kept in useErrorState / useRefusalError (each `set` is a new failure) or comes from useActionMutation (each try is). This
// reads every screen: a message whose sentence comes from a plain useState, directly or through a const, would be silent the second time.
const files = (dir: string): string[] => readdirSync(dir).flatMap((f) => {
  const p = join(dir, f);
  return statSync(p).isDirectory() ? (f === "__tests__" ? [] : files(p)) : p.endsWith(".tsx") ? [p] : [];
});
const SAYS = new Set(["ErrorAlert", "FormDialog", "ApprovalDialog"]);

function plainStates(name: string, code: string): { messages: number; plain: string[] } {
  const source = ts.createSourceFile(name, code, ts.ScriptTarget.Latest, true, ts.ScriptKind.TSX);
  const plain = new Set<string>();
  let messages = 0;
  const component = (fn: ts.Node) => {
    const states = new Map<string, string>(); // name -> the hook it comes from
    const consts = new Map<string, ts.Node>();
    const said: ts.Node[] = [];
    const visit = (n: ts.Node) => {
      if (ts.isVariableDeclaration(n) && n.initializer) {
        if (ts.isArrayBindingPattern(n.name) && ts.isCallExpression(n.initializer)) {
          const first = n.name.elements[0];
          if (first && ts.isBindingElement(first)) states.set(first.name.getText(source), n.initializer.expression.getText(source));
        } else if (ts.isIdentifier(n.name) && !ts.isFunctionLike(n.initializer)) consts.set(n.name.text, n.initializer);
      }
      if (ts.isJsxOpeningLikeElement(n) && SAYS.has(n.tagName.getText(source))) for (const a of n.attributes.properties)
        if (ts.isJsxAttribute(a) && a.name.getText(source) === "error" && a.initializer) { messages++; said.push(a.initializer); }
      ts.forEachChild(n, visit);
    };
    visit(fn);
    const seen = new Set<string>();
    const trace = (n: ts.Node) => {
      // `cond ? sentence : null`: the condition says when, the branches say what; both can carry the failure
      if (ts.isPropertyAccessExpression(n)) return trace(n.expression);
      if (ts.isIdentifier(n) && !seen.has(n.text)) {
        seen.add(n.text);
        if (/^useState$/.test(states.get(n.text) ?? "")) plain.add(`${name}: ${n.text}`);
        const of = consts.get(n.text);
        if (of) trace(of);
      }
      ts.forEachChild(n, trace);
    };
    said.forEach(trace);
  };
  for (const s of source.statements) component(s);
  return { messages, plain: [...plain] };
}

// States a message only asks «when» of (a dialog is open, a file is held): the failure itself is another state in the same expression.
const WHEN = /: (dialog|approval|confirm|confirmClear|editing|adding|open|formSaid|asked|undoing|current|busy|pending|draftId)$/;
// The line of a dialog's own form: drawn in place, it cannot be closed, so it stands until it is answered.
const STANDS = new Set(["src/features/hr/components/RunView.tsx: adj"]);

it("finds a sentence kept in useState, also through a const", () => {
  const found = plainStates("X.tsx", `function X() { const [e, setE] = useState(null); const [f] = useErrorState(null); const text = e ? "a" : null; return <><ErrorAlert error={text} /><ErrorAlert error={f} /></>; }`);
  expect(found).toEqual({ messages: 2, plain: ["X.tsx: e"] });
});

it("every message of every screen comes from a state that counts each failure", () => {
  const all = [...files("src/features"), ...files("src/components")].filter((f) => !f.startsWith("src/features/pos/")).map((f) => plainStates(f, readFileSync(f, "utf8")));
  expect(all.reduce((n, r) => n + r.messages, 0)).toBeGreaterThan(150);
  expect(all.flatMap((r) => r.plain).filter((x) => !WHEN.test(x) && !STANDS.has(x))).toEqual([]);
});
