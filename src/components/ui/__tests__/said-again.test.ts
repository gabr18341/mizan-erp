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
/** the fields: what is wrong with one is a mark at it, which its form moves to (Form), not a sentence that could be closed */
const FIELD = /^(Field|TextInput|Textarea|Select|SearchSelect|SearchSelectField|DateInput|DateRange|QuantityInput|CellInput|CellSelect|RadioGroup|FileInput|LineField|UnitField|[A-Z]\w*(Field|Input|Select))$/;
const FAILURE = /(^|[a-z])([eE]rrors?|[pP]roblem|[rR]efus(al|ed)|[fF]ailed|[fF]ailure)$/;

function plainStates(name: string, code: string): { messages: number; plain: string[] } {
  const source = ts.createSourceFile(name, code, ts.ScriptTarget.Latest, true, ts.ScriptKind.TSX);
  const plain = new Set<string>();
  let messages = 0;
  const component = (fn: ts.Node) => {
    const states = new Map<string, string>(); // name -> the hook it comes from
    const consts = new Map<string, ts.Node>(); // a value, or a function that is asked for it
    const said: ts.Node[] = [];
    const visit = (n: ts.Node) => {
      if (ts.isVariableDeclaration(n) && n.initializer) {
        if (ts.isArrayBindingPattern(n.name) && ts.isCallExpression(n.initializer)) {
          const first = n.name.elements[0];
          if (first && ts.isBindingElement(first)) states.set(first.name.getText(source), n.initializer.expression.getText(source));
        } else if (ts.isIdentifier(n.name)) consts.set(n.name.text, n.initializer);
      }
      if (ts.isFunctionDeclaration(n) && n.name && n.body && n !== fn) consts.set(n.name.text, n.body);
      if (ts.isJsxOpeningLikeElement(n)) {
        const tag = n.tagName.getText(source);
        for (const a of n.attributes.properties) if (ts.isJsxAttribute(a) && a.initializer) {
          const prop = a.name.getText(source);
          // a message itself, or a part of the screen that is handed the failure to say it
          if (SAYS.has(tag) ? prop === "error" : /^[A-Z]/.test(tag) && !FIELD.test(tag) && FAILURE.test(prop) && prop !== "rowError") { messages++; said.push(a.initializer); }
        }
      }
      ts.forEachChild(n, visit);
    };
    visit(fn);
    const seen = new Set<string>();
    const trace = (n: ts.Node) => {
      if (ts.isPropertyAccessExpression(n)) return trace(n.expression);
      if (ts.isIdentifier(n) && !seen.has(n.text)) {
        seen.add(n.text);
        if (states.get(n.text) === "useState") plain.add(`${name.replace(/^src\/(features\/)?/, "")}: ${n.text}`);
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

// The selling screen and its dialogs: the owner's ruling 5 leaves their messages as they are, beside the button. The back office's own page of the
// folder (PosPinSettings) is not among them. By name: a new file of the till's folder is read.
const TILL = new Set(["PosApp", "PosBrowser", "PosDialogs", "PosHandOver", "PosParked", "PosTill"].map((f) => `src/features/pos/components/${f}.tsx`)
  // and ruling 6: the pages of someone who is not signed in yet
  .concat(["TwoStep", "invite/InviteJoin", "invite/OwnInvitations"].map((f) => `src/features/platform/components/${f}.tsx`)));
/** A message asks these only WHEN (a dialog is open, a draft is held): the sentence is another state's. Screen by screen, so that a new one is seen. */
const WHEN = new Set<string>([
  "accounting/components/CashAccountsManager.tsx: editing",
  "accounting/components/TaxesManager.tsx: editing",
  "billing/components/AdminBilling.tsx: open",
  "billing/components/AdminBilling.tsx: editing",
  "inventory/components/stock/CountSheet.tsx: dialog",
  "inventory/components/stock/OpeningEntry.tsx: confirm",
  "inventory/components/stock/TransferActions.tsx: dialog",
  "inventory/components/stock/WriteOffActions.tsx: dialog",
  "inventory/components/stock/WriteOffActions.tsx: approval",
  "parties/components/PartyCategories.tsx: editing",
  "platform/components/AdminCompanies.tsx: open",
  "platform/components/AdminCompanies.tsx: confirm",
  "platform/components/ApprovalPinSettings.tsx: confirmClear",
  "platform/components/BranchesManager.tsx: editing",
  "platform/components/MembersManager.tsx: asked",
  "platform/components/MembersManager.tsx: formSaid",
  "purchases/components/OrderForm.tsx: supplierId",
  "purchases/components/PurchaseInvoiceForm.tsx: supplierId",
  "purchases/components/ReturnForm.tsx: supplierId",
  "sales/components/QuoteForm.tsx: lines",
  "sales/components/SaleForm.tsx: draftId",
  "sales/components/SaleForm.tsx: lines",
  // a dialog's own line and fields: drawn in place, they cannot be closed
  "hr/components/RunView.tsx: adj", "platform/components/WarehousesManager.tsx: code", "platform/components/WarehousesManager.tsx: local",
]);

it("finds a sentence kept in useState, also through a const", () => {
  const found = plainStates("X.tsx", `function X() { const [e, setE] = useState(null); const [f] = useErrorState(null); const text = e ? "a" : null; return <><ErrorAlert error={text} /><ErrorAlert error={f} /></>; }`);
  expect(found).toEqual({ messages: 2, plain: ["X.tsx: e"] });
});

it("also under any name, through a function, and handed to a part of the screen", () => {
  const plain = (body: string) => plainStates("X.tsx", `function X() { const [asked, set] = useState(null); ${body} }`).plain;
  expect(plain("return <ErrorAlert error={asked} />;")).toEqual(["X.tsx: asked"]);
  expect(plain("const text = () => asked; return <ErrorAlert error={text()} />;")).toEqual(["X.tsx: asked"]);
  expect(plain("function text() { return asked; } return <ErrorAlert error={text()} />;")).toEqual(["X.tsx: asked"]);
  expect(plain("return <Refusals serverError={asked} />;")).toEqual(["X.tsx: asked"]);
  expect(plain("return <TextInput error={asked} />;")).toEqual([]);
});

it("every message of every screen comes from a state that counts each failure", () => {
  const all = [...files("src/features"), ...files("src/components")].filter((f) => !TILL.has(f)).map((f) => plainStates(f, readFileSync(f, "utf8")));
  expect(all.reduce((n, r) => n + r.messages, 0)).toBeGreaterThan(150);
  const plain = all.flatMap((r) => r.plain);
  expect(plain.filter((x) => !WHEN.has(x))).toEqual([]);
  expect([...WHEN].filter((x) => !plain.includes(x))).toEqual([]); // the list follows the code down
});
