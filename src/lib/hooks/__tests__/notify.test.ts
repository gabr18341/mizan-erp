import { readdirSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";
import ts from "typescript";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { forget, snapshot, visible } from "@/components/ui/notify-store";

vi.mock("react", async (real) => ({ ...(await real<object>()), useContext: () => null, useCallback: (f: unknown) => f, useMemo: (f: () => unknown) => f() }));
vi.mock("next-intl", async (real) => ({ ...(await real<object>()), useTranslations: () => (k: string) => k }));
import { useNotify } from "../useNotify";

beforeEach(forget);
const shown = () => visible(snapshot()).map((n) => [n.doc?.label, n.list ?? n.text]);
const inv = (n: number) => ({ id: `i${n}`, label: `INV-${n}`, href: `/c/sales/invoices/i${n}` });

describe("an orange note says its document and is never lost unread (ruling 2)", () => {
  it("another document's warnings do not replace it; the same document's next answer to the same operation does", () => {
    // eslint-disable-next-line react-hooks/rules-of-hooks -- the hook's own hooks are stubbed above
    const notify = useNotify();
    notify.warnings(["a", "b"], inv(1), { op: "post" });
    notify.warnings(["c", "d"], inv(2), { op: "post" });
    notify.warnings(["e"], inv(1), { op: "cancel" });
    expect(shown()).toEqual([["INV-1", "e"], ["INV-2", ["c", "d"]], ["INV-1", ["a", "b"]]]);
    notify.warnings(["z"], inv(1), { op: "post" });
    expect(shown()).toEqual([["INV-1", "z"], ["INV-1", "e"], ["INV-2", ["c", "d"]]]);
  });
  it("«recorded before» of one record outlives a save of another, and ends with a save of its own", () => {
    // eslint-disable-next-line react-hooks/rules-of-hooks -- as above
    const notify = useNotify();
    notify.saved("saved", true, inv(1));
    notify.saved("saved", false, inv(2));
    expect(shown()).toEqual([[undefined, "saved"], ["INV-1", "recorded.before"]]);
    notify.saved("saved", false, inv(1));
    expect(shown()).toEqual([[undefined, "saved"]]);
  });
});

const sources = (dir: string): string[] => readdirSync(dir).flatMap((f) => {
  const p = join(dir, f);
  return statSync(p).isDirectory() ? (f === "__tests__" ? [] : sources(p)) : /\.tsx?$/.test(f) ? [p] : [];
});
const src = sources("src").map((f) => [f, readFileSync(f, "utf8")] as const);

/** each call of `named` in a source, and the text of its nearest function that has a name or belongs to a named one */
const parse = (f: string, code: string) => ts.createSourceFile(f, code, ts.ScriptTarget.Latest, true, ts.ScriptKind.TSX);
const each = (n: ts.Node, visit: (n: ts.Node) => void) => { visit(n); ts.forEachChild(n, (c) => each(c, visit)); };

/** The calls whose document is, or can be, nothing at all: null or undefined anywhere in it. */
function withoutDocument(f: string, code: string): string[] {
  const out: string[] = [];
  each(parse(f, code), (n) => {
    if (!ts.isCallExpression(n) || !ts.isPropertyAccessExpression(n.expression) || n.expression.expression.getText() !== "notify") return;
    const at = { warning: 1, warnings: 1, saved: 2 }[n.expression.name.text];
    if (at === undefined || !n.arguments[at]) return;
    let nothing = false;
    each(n.arguments[at], (x) => { if (x.kind === ts.SyntaxKind.NullKeyword || (ts.isIdentifier(x) && x.text === "undefined")) nothing = true; });
    if (nothing) out.push(f.replace("src/", ""));
  });
  return out;
}

it("a warning with no document says why: tsc asks every call for one, and these alone may pass none", () => {
  expect(withoutDocument("X.tsx", "notify.warnings(list, id ? doc : null, { op }); notify.warning(t('a'), (null as null)); notify.saved(t('a'), again, undefined); notify.warning(t('a'), doc);")).toHaveLength(3);
  const none = src.filter(([f]) => !f.startsWith("src/app/design/")).flatMap(([f, s]) => withoutDocument(f, s));
  // an item saved from its own page has its id; a share link, and a page that did not refresh, have no document
  expect(none.sort()).toEqual(["features/inventory/components/ItemForm.tsx", "features/sales/components/RevokeShareLink.tsx", "lib/hooks/useSettledRefresh.tsx"]);
});

it("every way out of the account forgets the notes: each caller of the sign-out, and the frame of the pages for who is not signed in", () => {
  const outs = src.filter(([f, s]) => /logout(Everywhere)?Action\b/.test(s) && !/actions\.ts$/.test(f)).map(([f]) => f);
  expect(outs.length).toBeGreaterThanOrEqual(4);
  const text = new Map(src);
  // SignOutDialog tells the shell, which forgets
  for (const f of outs) expect(text.get(f === "src/components/SignOutDialog.tsx" ? "src/components/AppShell.tsx" : f), f).toMatch(/\bforget(Notes)?\(\)/);
  expect(text.get("src/components/AuthFrame.tsx")).toContain("<ForgetNotes />");
});

/** The functions that read the page again without a word: neither a note, nor a way to tell the screen that opened them. */
function silent(f: string, code: string): string[] {
  const source = parse(f, code);
  const out = new Set<string>();
  each(source, (n) => {
    if (!ts.isCallExpression(n) || !/^(router\.)?refresh$/.test(n.expression.getText(source))) return;
    let fn: ts.Node | undefined = n.parent;
    while (fn && !ts.isFunctionLike(fn)) fn = fn.parent;
    if (!fn || /\bnotify\b|sayWarnings\(|\bsay\(|\bapplied\(|\bon(Saved|Done|Added|Posted|Unmark)\(/.test(fn.getText(source))) return;
    const name = ts.isFunctionDeclaration(fn) && fn.name ? fn.name.text : ts.isVariableDeclaration(fn.parent) ? fn.parent.name.getText(source) : "inline";
    out.add(`${f.replace("src/features/", "")}: ${name}`);
  });
  return [...out];
}

it("every operation that reads the page again says what it did (ruling 4), function by function", () => {
  expect(silent("X.tsx", "function A() { async function stop() { await x(); router.refresh(); } async function go() { notify.success(a); refresh(); } }")).toEqual(["X.tsx: stop"]);
  const found = src.filter(([f]) => f.startsWith("src/features/") && f.endsWith(".tsx")).flatMap(([f, s]) => silent(f, s));
  expect(found.sort()).toEqual([
    "accounting/components/JournalEditor.tsx: recordedBefore",
    "attachments/components/AttachmentsPanel.tsx: call",
    "inventory/components/PriceListsManager.tsx: inline",
    "inventory/components/stock/CountSheet.tsx: askPost",
    "inventory/components/stock/TransferEditor.tsx: inline",
    "inventory/components/stock/VoucherEditor.tsx: inline",
    "inventory/components/stock/WriteOffEditor.tsx: inline",
    "platform/components/ApprovalPinSettings.tsx: send",
    "platform/components/LoginForm.tsx: onSubmit",
    "platform/components/PosEntry.tsx: adopt",
    "platform/components/PosEntry.tsx: approve",
    "platform/components/PosEntry.tsx: inline",
    "platform/components/PosEntry.tsx: onVisible",
    "platform/components/SignupForm.tsx: onSubmit",
    "platform/components/TwoStep.tsx: disable",
    "platform/components/TwoStep.tsx: enrolled",
  ]);
});
