// The scanner of branch-links.test.ts: every link to a page of the company must keep the shell's branch (`?branch=`, R42). Pure: takes sources.
import ts from "typescript";

/** What makes a link keep the branch: its argument is a path. (`base(ctx, …)` of the stock views is hrefWithBranch itself.) */
const KEEPERS = new Set(["hrefWithBranch", "carryBranch", "keepBranch"]);
/** A link meant to leave the branch behind says why: `// branch-free: <reason>` on the line of the link or of its path, or the line above. */
export const OPT_OUT = "branch-free:";

type Source = { file: string; text: string };
export type Dropped = { file: string; line: number; code: string };

const isCompanyPath = (n: ts.Node) => ts.isTemplateExpression(n) && n.head.text === "/" && /(^|\.)(companyId|company\.id)$/.test(n.templateSpans[0].expression.getText());
const callee = (n: ts.CallExpression) => (ts.isIdentifier(n.expression) ? n.expression.text : ts.isPropertyAccessExpression(n.expression) ? n.expression.name.text : "");

/** The value passes through these to where it is used; anything else (a comparison, a cache call…) is not a link. */
function passes(p: ts.Node, child: ts.Node): boolean {
  return (ts.isConditionalExpression(p) && p.condition !== child) || ts.isParenthesizedExpression(p) || ts.isTemplateSpan(p) || ts.isTemplateExpression(p) || ts.isJsxExpression(p)
    || ts.isAsExpression(p) || ts.isNonNullExpression(p)
    || (ts.isBinaryExpression(p) && [ts.SyntaxKind.QuestionQuestionToken, ts.SyntaxKind.BarBarToken, ts.SyntaxKind.AmpersandAmpersandToken, ts.SyntaxKind.PlusToken].includes(p.operatorToken.kind));
}

export function droppedBranches(sources: Source[]): Dropped[] {
  const files = sources.map((s) => ({ ...s, ast: ts.createSourceFile(s.file, s.text, ts.ScriptTarget.Latest, true, ts.ScriptKind.TSX) }));
  // functions that give a bare company path back (collectHref, customerHref…): a call of one is a path like any other; found until none is new
  const builders = new Set(["withReturn", "carryReturn"]);
  let out: Dropped[] = [];
  for (let known = -1; known !== builders.size;) {
    known = builders.size;
    out = files.flatMap(({ file, text, ast }) => scan(file, text, ast, builders));
  }
  return out;
}

function scan(file: string, text: string, ast: ts.SourceFile, builders: Set<string>): Dropped[] {
  const lines = text.split("\n");
  const found = new Map<number, Dropped>();
  const seen = new Set<ts.Node>();
  const optedOut = (line: number) => [lines[line], lines[line - 1]].some((l) => l?.includes(OPT_OUT));
  const lineOf = (n: ts.Node) => ast.getLineAndCharacterOfPosition(n.getStart()).line;
  const report = (n: ts.Node) => {
    const line = lineOf(n);
    if (optedOut(line)) return;
    found.set(n.getStart(), { file, line: line + 1, code: n.getText().replace(/\s+/g, " ").slice(0, 160) });
  };
  /** Follows one path from where it is written to where it is used. */
  const follow = (n: ts.Node): void => {
    if (seen.has(n)) return;
    seen.add(n);
    let child = n;
    let p = n.parent;
    while (passes(p, child)) { child = p; p = p.parent; }
    if (ts.isCallExpression(p) && p.expression !== child) {
      const name = callee(p);
      if (KEEPERS.has(name)) return;
      if (builders.has(name)) return follow(p);
      if (name === "push" || name === "replace" || name === "redirect") report(child);
      return;
    }
    if (ts.isJsxAttribute(p)) { if (/^(href|back|path)$|Href$/.test(p.name.getText())) report(child); return; }
    if (ts.isPropertyAssignment(p)) { if (/^(href|back|statement|pay|newOrder|newSale|quickBuy|collect)$|Href$/.test(p.name.getText())) report(child); return; }
    if (ts.isVariableDeclaration(p) && ts.isIdentifier(p.name)) {
      const name = p.name.text;
      let scope: ts.Node = p;
      while (!ts.isBlock(scope) && !ts.isSourceFile(scope)) scope = scope.parent;
      const uses = (x: ts.Node): void => {
        if (ts.isIdentifier(x) && x.text === name && x !== (p as ts.VariableDeclaration).name
          && !(ts.isPropertyAccessExpression(x.parent) && x.parent.name === x) && !(ts.isJsxAttribute(x.parent)) && !(ts.isPropertyAssignment(x.parent) && x.parent.name === x)) follow(x);
        ts.forEachChild(x, uses);
      };
      uses(scope);
      return;
    }
    // a function that returns it: its callers are followed instead
    const fn = ts.isReturnStatement(p) ? enclosing(p) : ts.isArrowFunction(p) && p.body === child ? p : null;
    const fnName = fn && (ts.isFunctionDeclaration(fn) ? fn.name?.text : ts.isVariableDeclaration(fn.parent) ? fn.parent.name.getText() : null);
    if (fnName) builders.add(fnName);
  };
  const visit = (n: ts.Node): void => {
    if (isCompanyPath(n) || (ts.isCallExpression(n) && builders.has(callee(n)) && n.arguments.some((a) => /(^|\.)companyId$/.test(a.getText())))) {
      if (!optedOut(lineOf(n))) follow(n);
    }
    ts.forEachChild(n, visit);
  };
  visit(ast);
  return [...found.values()];
}

function enclosing(n: ts.Node): ts.Node | null {
  for (let p = n.parent; p; p = p.parent) if (ts.isFunctionLike(p)) return p;
  return null;
}
