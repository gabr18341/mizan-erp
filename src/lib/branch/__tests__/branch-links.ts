// The scanner of branch-links.test.ts: every link to a page of the company must keep the shell's branch (`?branch=`, R42). Pure: takes sources.
import ts from "typescript";

/** What makes a link keep the branch: its argument is a path. (`base(ctx, …)` of the stock views is hrefWithBranch itself.) */
const KEEPERS = new Set(["hrefWithBranch", "carryBranch", "keepBranch"]);
/** A link component that keeps it itself. */
const BRANCH_LINK = "KeepBranchLink";
/** A link meant to leave the branch behind says why: `// branch-free: <reason>` on the line of the link or of its path, that line only. */
export const OPT_OUT = "branch-free:";

type Source = { file: string; text: string };
export type Dropped = { file: string; line: number; code: string };

/** `/${…}/…`: every page address that starts with a value is a company's, whatever the variable is called. */
const isCompanyPath = (n: ts.Node) => ts.isTemplateExpression(n) && n.head.text === "/" && /^(\/|\?|$)/.test(n.templateSpans[0].literal.text);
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
  const optedOut = (line: number) => lines[line].includes(OPT_OUT);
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
      // the way back is an address of its own: the branch around it does not reach it
      if (name === "withReturn" && p.arguments[1] === child) return report(child);
      if (name === "encodeURIComponent" && returns(p)) return report(child);
      if (name === "push" || name === "replace" || name === "redirect" || name === "assign") return report(child);
      return follow(p); // a function that may give the address back, changed (auditHref…)
    }
    if (ts.isJsxAttribute(p) && p.name.getText() === "action") { if (!formKeepsBranch(p.parent.parent)) report(child); return; }
    if (ts.isBinaryExpression(p) && p.operatorToken.kind === ts.SyntaxKind.EqualsToken && /location(\.href)?$/.test(p.left.getText())) return report(child);
    if (ts.isJsxAttribute(p) && BRANCH_LINK === (p.parent.parent as ts.JsxOpeningLikeElement).tagName.getText()) return;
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
    // the page on screen (usePathname) as the way back: it comes without its query
    if (ts.isCallExpression(n) && callee(n) === "encodeURIComponent" && returns(n) && ts.isIdentifier(n.arguments[0])
      && new RegExp(`const ${n.arguments[0].text} = usePathname\\(`).test(text)) report(n);
    ts.forEachChild(n, visit);
  };
  visit(ast);
  return [...found.values()];
}

/** `…return=${here}`. */
function returns(n: ts.Node): boolean {
  if (!ts.isTemplateSpan(n.parent)) return false;
  const all = n.parent.parent;
  const i = all.templateSpans.indexOf(n.parent);
  return (i === 0 ? all.head.text : all.templateSpans[i - 1].literal.text).endsWith("return=");
}

/** A GET form replaces the query: it must send the branch itself (a branch field, a hidden input, or `keep`). */
function formKeepsBranch(tag: ts.Node): boolean {
  const el = ts.isJsxOpeningElement(tag) ? tag.parent : tag;
  let kept = false;
  const visit = (n: ts.Node): void => {
    if (ts.isJsxAttribute(n) && n.name.getText() === "name" && /^"branch"$|BRANCH_PARAM/.test(n.initializer?.getText() ?? "")) kept = true;
    // `keep` spelled out must name the branch; passed on as a value, it is checked where it is spelled out
    if (ts.isJsxAttribute(n) && n.name.getText() === "keep") kept ||= /branch/i.test(n.initializer!.getText()) || /^\{\w+\}$/.test(n.initializer!.getText());
    if (ts.isCallExpression(n) && n.expression.getText() === "Object.entries") kept ||= /branch|^keep$/i.test(n.arguments[0].getText());
    ts.forEachChild(n, visit);
  };
  visit(el);
  return kept;
}

function enclosing(n: ts.Node): ts.Node | null {
  for (let p = n.parent; p; p = p.parent) if (ts.isFunctionLike(p)) return p;
  return null;
}
