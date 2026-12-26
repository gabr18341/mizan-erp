import { beforeEach, describe, expect, it, vi } from "vitest";
import type { ReactElement } from "react";
import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { forget, push, snapshot, visible } from "@/components/ui/notify-store";
import { SavedBefore } from "@/components/ui/SavedBefore";
import { recordedIn } from "@/lib/actions/recorded";
import type { ActionResult } from "@/lib/actions/result";
import { documentPlace } from "@/lib/branch/document-default";
import { driveForm } from "@/lib/__tests__/form-driver";
import { useCreateOnce } from "../useCreateOnce";

// Every create that is no document, both ways: the real form, action, schema and service over tables that stand in for the database, whose RPCs keep
// a request id as 20270122000007 does (same id and content: the first answer, replayed; other content: conflict). (1) The answer was lost: the same
// press again makes no second record and is a success that says «recorded before»; a changed one names what was recorded, and one more press records
// HIS content. (2) A second record is meant: recorded at once, with no question, whether the first press never arrived, an older one of the same
// name is there, or he adds an equal one after a success.
type Row = Record<string, unknown>;
const net = vi.hoisted(() => ({ kept: new Map<string, { hash: string; answer: unknown }>(), mode: "ok" as "ok" | "never" | "lost", last: undefined as unknown, push: vi.fn(), added: vi.fn(), tables: {} as Record<string, Record<string, unknown>[]>, calls: [] as string[], said: [] as unknown[] }));
const wire = vi.hoisted(() => async (real: () => Promise<object>) => Object.fromEntries(Object.entries(await real()).map(([k, f]) => [k, async (i: unknown) => {
  net.last = undefined;
  if (net.mode === "never") throw new Error("offline");
  const r = await (f as (x: unknown) => Promise<unknown>)(i);
  if (net.mode === "lost") throw new Error("offline");
  return (net.last = r);
}])));
vi.mock("@/features/sales/actions", wire);
vi.mock("@/features/purchases/actions", wire);
vi.mock("@/features/hr/actions", wire);
vi.mock("@/features/accounting/actions", wire);
vi.mock("@/features/inventory/actions", wire);
vi.mock("@/features/platform/actions", wire);
vi.mock("@/features/billing/actions", wire);
vi.mock("next-intl", () => ({ useTranslations: () => Object.assign((k: string, v?: unknown) => { if (v) net.said.push([k, v]); return k; }, { has: () => true, raw: (k: string) => k }), useLocale: () => "ar" }));
vi.mock("next/navigation", () => ({ useSearchParams: () => new URLSearchParams(), useRouter: () => ({ refresh() {}, push: net.push, replace() {} }) }));
vi.mock("@/lib/hooks/useActionForm", () => ({ useActionForm: (f: (i: unknown) => Promise<unknown>) => ({ submit: (i: unknown) => f(i).catch(() => undefined), pending: false, fields: {}, error: null, requestFailed: false, refusal: null, result: net.last }) }));

/** The create RPCs: the table, the column a name is kept in, and what makes a second one refused (unique) or put in its place (replaces). */
const RPC = vi.hoisted((): Record<string, { table: string; row: (a: Record<string, never>) => Record<string, unknown>; one?: string[]; replaces?: string[] }> => {
  const of = (arg: string, more: (a: Record<string, never>) => object = () => ({})) => (a: Record<string, never>) => ({ ...(a[arg] as object), ...more(a) });
  return {
    customer_upsert: { table: "customers", row: of("p_customer") }, supplier_upsert: { table: "suppliers", row: of("p_supplier") }, employee_upsert: { table: "employees", row: of("p_employee") },
    item_upsert: { table: "items", row: of("p_item"), one: ["code"] }, unit_upsert: { table: "units", row: of("p_unit"), one: ["name_ar"] }, item_category_upsert: { table: "item_categories", row: of("p_category"), one: ["name_ar", "parent_id"] },
    price_list_upsert: { table: "price_lists", row: of("p_price_list"), one: ["name_ar"] }, stock_voucher_reason_upsert: { table: "stock_voucher_reasons", row: of("p_reason"), one: ["name_ar", "direction"] },
    account_upsert: { table: "accounts", row: of("p_account"), one: ["code"] }, cash_account_upsert: { table: "cash_accounts", row: of("p_cash_account") }, tax_upsert: { table: "taxes", row: of("p_tax") },
    branch_upsert: { table: "branches", row: of("p_branch"), one: ["code"] }, warehouse_upsert: { table: "warehouses", row: of("p_warehouse"), one: ["code"] },
    department_upsert: { table: "departments", row: of("p_department"), one: ["name_ar"] }, leave_type_upsert: { table: "leave_types", row: of("p_leave_type") },
    payroll_line_adjust: { table: "payroll_adjustments", row: of("p_adjustment", (a) => ({ line_id: a.p_line_id })) },
    employee_salary_set: { table: "employee_salary", row: of("p_salary", (a) => ({ employee_id: a.p_employee_id })), replaces: ["employee_id", "effective_from"] },
    employee_component_set: { table: "employee_components", row: of("p_component", (a) => ({ employee_id: a.p_employee_id })), replaces: ["employee_id", "component_id", "effective_from"] },
    payroll_run_create: { table: "payroll_runs", row: (a) => ({ month: a.p_month, branch_id: a.p_branch_id ?? null, kind: "regular", status: "draft", number: `PR-${a.p_month}` }), one: ["month", "branch_id"] },
    member_invite: { table: "company_members", row: (a) => ({ invited_email: a.p_email, role: a.p_role, status: "invited" }), one: ["invited_email"] },
    admin_plan_upsert: { table: "plans", row: of("p_plan"), replaces: ["code"] }, admin_payment_method_upsert: { table: "methods", row: of("p_method") },
    barcode_generate_v2: { table: "item_barcodes", row: (a) => ({ item_unit_id: a.p_item_unit_id, barcode: `20${(net.tables.item_barcodes ?? []).length}` }) },
  };
});
vi.mock("@/lib/supabase/server", () => ({ createServerClient: async () => ({
  auth: { getClaims: async () => ({ data: { claims: { sub: "me" } }, error: null }) },
  rpc: async (name: string, a: Record<string, never>) => {
    net.calls.push(name);
    const done = (data: unknown) => ({ data, error: null, status: 200 });
    if (name === "member_invite_reissue") return done({ member_id: a.p_member_id, invite_token: "new-link" });
    const r = RPC[name], rows = (net.tables[r.table] ??= []);
    // private.create_claim: the id leaves the payload, the content is compared without it
    const payload = Object.values(a).find((v) => v && typeof v === "object" && !Array.isArray(v)) as { request_id?: string } | undefined;
    const request = payload?.request_id ?? (a.p_request_id as string | undefined);
    if (payload) delete payload.request_id;
    const hash = JSON.stringify([name, a]), was = request ? net.kept.get(request) : undefined;
    if (was && was.hash !== hash) return { data: null, error: { message: "VALIDATION_FAILED", code: "P0001", details: JSON.stringify({ errors: [{ field: "request_id", code: "conflict" }], kept: was.answer }) }, status: 400 };
    if (was) return done(typeof was.answer === "string" ? was.answer : { ...(was.answer as object), replayed: true });
    const keep = (data: unknown) => { if (request) net.kept.set(request, { hash, answer: data }); return done(data); };
    const row = r.row(a), now = new Date().toISOString();
    const like = (keys?: string[]) => keys && rows.find((x) => keys.every((k) => (x[k] ?? null) === (row[k] ?? null)));
    if (like(r.one)) return { data: null, error: { message: "DUPLICATE", code: "P0001", details: "{}" }, status: 400 };
    const old = like(r.replaces);
    if (old) Object.assign(old, row, { updated_at: now, updated_by: "me" });
    const kept = old ?? { ...row, id: `${r.table}-${rows.length + 1}`, company_id: a.p_company_id ?? null, created_at: now, created_by: "me", updated_at: now, updated_by: "me" };
    if (!old) rows.push(kept);
    if (name === "barcode_generate_v2") return keep(kept.barcode);
    if (name === "member_invite") (net.tables.member_branches ??= []).push(...(a.p_branch_ids as string[]).map((b) => ({ company_id: a.p_company_id, member_id: kept.id, branch_id: b })));
    return keep(name === "payroll_line_adjust" ? { id: "the-run", adjustment_id: kept.id } : name === "member_invite" ? { member_id: kept.id, invite_token: "first-link" } : name === "admin_plan_upsert" ? { code: kept.code, name: kept.name } : { id: kept.id, code: "C", name_ar: kept.name_ar });
  },
  from: (t: string) => {
    let rows = [...(net.tables[t] ?? [])];
    const q = {
      select: () => q, eq: (c: string, v: unknown) => { rows = rows.filter((x) => x[c] === v); return q; },
      filter: (c: string, _o: "in", v: string) => { const list = JSON.parse(`[${v.slice(1, -1)}]`) as unknown[]; rows = rows.filter((x) => list.includes(x[c])); return q; },
      gte: (c: string, v: string) => { rows = rows.filter((x) => String(x[c]) >= v); return q; },
      order: (c: string) => { rows.sort((a, b) => String(b[c]).localeCompare(String(a[c]))); return q; },
      then: (f: (r: object) => void) => f({ data: rows, error: null }), limit: async (n: number) => ({ data: rows.slice(0, n), error: null }), maybeSingle: async () => ({ data: rows[0] ?? null, error: null }),
    };
    return q;
  },
}) }));

import { CashAccountsManager } from "@/features/accounting/components/CashAccountsManager";
import { ChartOfAccounts } from "@/features/accounting/components/ChartOfAccounts";
import { TaxesManager } from "@/features/accounting/components/TaxesManager";
import { AdminMethods, AdminPlans } from "@/features/billing/components/AdminBilling";
import { EmployeeForm } from "@/features/hr/components/EmployeeForm";
import { HrSettingsForm } from "@/features/hr/components/HrSettingsForm";
import { PayPanel } from "@/features/hr/components/PayPanel";
import { RunCreate } from "@/features/hr/components/RunCreate";
import { RunView } from "@/features/hr/components/RunView";
import { CategoriesManager } from "@/features/inventory/components/CategoriesManager";
import { ItemForm } from "@/features/inventory/components/ItemForm";
import { PriceListsManager } from "@/features/inventory/components/PriceListsManager";
import { UnitsManager } from "@/features/inventory/components/UnitsManager";
import { VoucherReasons } from "@/features/inventory/components/settings/VoucherReasons";
import { BranchesManager } from "@/features/platform/components/BranchesManager";
import { MembersManager } from "@/features/platform/components/MembersManager";
import { WarehousesManager } from "@/features/platform/components/WarehousesManager";
import { SupplierForm } from "@/features/purchases/components/SupplierForm";
import { SupplierQuickAdd } from "@/features/purchases/components/SupplierQuickAdd";
import { CustomerForm } from "@/features/sales/components/CustomerForm";
import { CustomerQuickAdd } from "@/features/sales/components/CustomerQuickAdd";

const id = (n: number) => `${String(n).padStart(8, "0")}-1111-4111-8111-111111111111`;
const C = id(1), A = id(2), B = id(3), E = id(4), L = id(5), K1 = id(6), K2 = id(7), U = id(8), G = id(9);
const place = documentPlace([{ id: A, code: "A", nameAr: "A", isActive: true, createdAt: "2026-12-01" }], null, "ar");
vi.stubGlobal("window", { location: { search: "", pathname: "/c", origin: "" }, history: { replaceState() {} }, addEventListener() {}, removeEventListener() {} });
const typed = new Map<string, string>();
vi.stubGlobal("FormData", class { get(k: string) { return typed.get(k) ?? null; } getAll(k: string) { return typed.get(`all:${k}`)?.split(",") ?? []; } });
type Driven = ReturnType<typeof driveForm>;
const wait = () => new Promise((r) => setTimeout(r, 5));
const click = (label: string) => (f: Driven) => (f.elements().find((e) => (Array.isArray(e.props.children) ? e.props.children[0] : e.props.children) === label && "onClick" in e.props)!.props.onClick as () => void)();
const field = (o: Record<string, string>) => (f: Driven) => { for (const [k, v] of Object.entries(o)) f.change(k, v); };
const values = (o: Record<string, string>) => () => { for (const [k, v] of Object.entries(o)) typed.set(k, v); };
/** The dialog a manager opens, made anew each time as React does; the manager holds the rest. */
const inDialog = (name: string) => (m: Driven) => driveForm(m.elements().find((e) => (typeof e.type === "function" && e.type.name === name) || (name === "" && "onAdded" in e.props))!);
const dialogTitled = (title: string) => function titled(f: Driven) { return ({ ...f, submit: async () => { (f.elements().find((e) => e.props.title === title)!.props.onSubmit as (e: unknown) => void)({ preventDefault() {} }); await wait(); } }); };
function HeldCustomer() { return <CustomerQuickAdd companyId={C} doc="invoice" once={useCreateOnce()} open onClose={() => {}} onAdded={net.added} defaultType="individual" />; }
function HeldSupplier() { return <SupplierQuickAdd companyId={C} once={useCreateOnce()} open onClose={() => {}} onAdded={net.added} />; }

type Case = {
  form: () => ReactElement; open?: (m: Driven) => void; at?: (m: Driven) => Driven; table: string; type: (f: Driven) => void;
  /** an older record of his under the same name, other in what tells it apart; `has`: his own content, as it must be stored */
  older: Row; has: Row;
  /** the database refuses another like it: what he changes to record it */
  other?: (f: Driven) => void; replaces?: boolean; about?: string;
  /** a change of his after the lost answer, for the ones whose name need not be another; `now`: his content then */
  edit?: (f: Driven) => void; now?: Row;
};
const line = { id: L, employeeId: E, employeeCode: "E1", fullName: "سارة", branchId: A, net: 0, paidAmount: 0, salaryBasic: 1, adjustments: 0, adjustmentRows: [], absences: 0, advances: 0 };
const kinds = [{ id: K1, nameAr: "سكن", isActive: true, kind: "allowance", calc: "fixed", rate: 1 }, { id: K2, nameAr: "نقل", isActive: true, kind: "allowance", calc: "fixed", rate: 1 }] as never;
const pay = () => <PayPanel companyId={C} employeeId={E} hiredOn="2026-01-01" today="2026-12-22" salaries={[]} components={[]} catalog={kinds} canWrite />;
const hr = () => <HrSettingsForm companyId={C} settings={null} leaveTypes={[]} departments={[]} components={null} canPay />;
const cases: Record<string, Case> = {
  customer: { form: () => <CustomerForm companyId={C} customer={null} branches={[]} priceLists={[]} canManage memberAllBranches back={null} focus={null} />, table: "customers", type: field({ name: "علي", phone: "0912345672" }),
    older: { name: "علي", phone: "+249912345671" }, has: { phone: "+249912345672" }, about: "+249912345672", edit: field({ phone: "0912345673" }), now: { phone: "+249912345673" } },
  "customer from the sale": { form: () => <HeldCustomer />, at: inDialog(""), table: "customers", type: field({ name: "علي", phone: "0912345672" }), older: { name: "علي", phone: "+249912345671" }, has: { phone: "+249912345672" }, about: "+249912345672", edit: field({ phone: "0912345673" }), now: { phone: "+249912345673" } },
  supplier: { form: () => <SupplierForm companyId={C} supplier={null} canManage /> as ReactElement, table: "suppliers", type: field({ name: "مورد", phone: "0922" }), older: { name: "مورد", phone: "0911" }, has: { phone: "0922" }, about: "0922", edit: field({ phone: "0933" }), now: { phone: "0933" } },
  "supplier from the invoice": { form: () => <HeldSupplier />, at: inDialog(""), table: "suppliers", type: field({ name: "مورد", phone: "0922" }), older: { name: "مورد", phone: "0911" }, has: { phone: "0922" }, about: "0922", edit: field({ phone: "0933" }), now: { phone: "0933" } },
  employee: { form: () => <EmployeeForm contact={null} companyId={C} employee={null} branches={[{ value: A, label: "أ" }]} departments={[]} members={[]} defaultBranchId={A} today="2026-12-22" canManage /> as ReactElement, table: "employees",
    type: field({ name: "محمد", phone: "0912345672" }), older: { full_name: "محمد", phone: "0911" }, has: { full_name: "محمد" }, edit: field({ name: "محمد علي" }), now: { full_name: "محمد علي" } },
  item: { form: () => <ItemForm companyId={C} detail={null} categories={[]} units={[{ id: U, nameAr: "حبة", nameEn: null, isActive: true, allowsFractions: false }] as never} priceLists={[]} taxes={[]} branches={[]} canManage canPrices costVisible={false} costLabels={{} as never} />,
    table: "items", type: field({ code: "S1", nameAr: "شاي" }), older: { code: "S1", name_ar: "سكر" }, has: { name_ar: "شاي" }, about: "شاي", other: field({ code: "S2" }) },
  unit: { form: () => <UnitsManager companyId={C} units={[]} canManage />, open: click("add"), at: inDialog("UnitDialog"), table: "units", type: field({ nameAr: "كرتون" }), older: { name_ar: "كرتون" }, has: {}, other: field({ nameAr: "كرتون 12" }) },
  category: { form: () => <CategoriesManager companyId={C} categories={[]} canManage />, open: click("add"), at: inDialog("CategoryDialog"), table: "item_categories", type: field({ nameAr: "عصير" }), older: { name_ar: "عصير", parent_id: G }, has: { name_ar: "عصير" }, edit: field({ nameAr: "عصير 2" }), now: { name_ar: "عصير 2" } },
  "price list": { form: () => <PriceListsManager companyId={C} lists={[]} categories={[]} canManage />, open: click("add"), at: inDialog("ListDialog"), table: "price_lists", type: field({ nameAr: "جملة" }), older: { name_ar: "جملة" }, has: {}, other: field({ nameAr: "جملة 2" }) },
  "voucher reason": { form: () => <VoucherReasons companyId={C} reasons={[]} accounts={[]} canManage />, open: click("add"), at: inDialog("ReasonDialog"), table: "stock_voucher_reasons", type: field({ nameAr: "تلف" }), older: { name_ar: "تلف", direction: "issue" }, has: { direction: "issue" }, other: field({ nameAr: "تلف 2" }) },
  account: { form: () => <ChartOfAccounts companyId={C} canManage accounts={[{ id: G, code: "1", nameAr: "g", nameEn: null, isGroup: true, isActive: true, parentId: null, normalBalance: "debit", type: "asset" }] as never} />, open: click("add"), at: inDialog("AddAccountDialog"), table: "accounts",
    type: (f) => { f.change("parent", G, "value"); f.change("code", "11"); typed.set("nameAr", "بنك"); }, older: { code: "11", name_ar: "خزينة" }, has: { name_ar: "بنك" }, about: "بنك", other: field({ code: "12" }) },
  "cash box": { form: () => <CashAccountsManager companyId={C} boxes={[]} branches={[{ id: B, nameAr: "ب", nameEn: null, code: "B", isActive: true }] as never} canManage defaultBranchId={A} />, open: click("add"), table: "cash_accounts", type: values({ name: "خزينة", kind: "cash", branch: A, currency: "SDG" }),
    older: { name: "خزينة", branch_id: B }, has: { branch_id: A }, edit: values({ branch: B }), now: { branch_id: B } },
  tax: { form: () => <TaxesManager companyId={C} taxes={[]} accounts={[]} canManage /> as ReactElement, table: "taxes", type: values({ name: "ضريبة", rate: "15", kind: "standard" }), older: { name_ar: "ضريبة", rate: 5 }, has: { name_ar: "ضريبة" }, edit: values({ rate: "17" }), now: { name_ar: "ضريبة" } },
  branch: { form: () => <BranchesManager companyId={C} branches={[]} />, table: "branches", type: values({ code: "KH", nameAr: "الخرطوم" }), older: { code: "KH", name_ar: "كسلا" }, has: { name_ar: "الخرطوم" }, about: "الخرطوم", other: values({ code: "KH2" }) },
  warehouse: { form: () => <WarehousesManager companyId={C} branches={[{ id: A, code: "A", nameAr: "أ", nameEn: null, isActive: true } as never]} warehouses={[]} canManage current={A} defaultBranch={A} />, open: click("add"), at: inDialog("WarehouseDialog"), table: "warehouses",
    type: field({ code: "W1", nameAr: "الرئيسي" }), older: { code: "W1", name_ar: "الفرعي" }, has: { name_ar: "الرئيسي" }, about: "الرئيسي", other: field({ code: "W2" }) },
  department: { form: hr, open: click("addDepartment"), at: dialogTitled("deptTitle"), table: "departments", type: field({ name: "المبيعات" }), older: { name_ar: "المبيعات" }, has: {}, other: field({ name: "المبيعات 2" }) },
  "leave type": { form: hr, open: click("addLeave"), at: dialogTitled("leaveTitle"), table: "leave_types", type: field({ name: "سنوية", annualDays: "20" }), older: { name_ar: "سنوية", annual_days: 10 }, has: { annual_days: 20 }, edit: field({ annualDays: "21" }), now: { annual_days: 21 } },
  "payslip addition": { form: () => <RunView companyId={C} run={{ id: id(20), number: "PR-1", month: "2026-12-01", kind: "regular", status: "draft", branchId: null, exchangeRate: null, lines: [line] } as never} branchNames={{}} boxes={[]} place={place} can={{ prepare: true, post: true }} openCorrection={null} />,
    open: click("adjust"), table: "payroll_adjustments", type: field({ amount: "50", reason: "عيد" }), older: { reason: "عيد", amount: 100, line_id: L }, has: { amount: 50 }, about: "50", edit: field({ amount: "60" }), now: { amount: 60 } },
  "payment method": { form: () => <AdminMethods methods={[]} />, open: click("newMethod"), table: "methods", type: values({ nameAr: "بنكك", accountNumber: "2" }), older: { name_ar: "بنكك", account_number: "1" }, has: { account_number: "2" }, edit: values({ accountNumber: "3" }), now: { account_number: "3" } },
  salary: { form: pay, open: click("set"), table: "employee_salary", type: field({ basic: "900" }), older: { employee_id: E, effective_from: "2026-01-01", basic: 500 }, has: { basic: 900 }, replaces: true, edit: field({ basic: "950" }), now: { basic: 950 } },
  "salary component": { form: pay, open: click("addComponent"), table: "employee_components", type: field({ rateAmount: "9" }), older: { employee_id: E, component_id: K1, effective_from: "2026-01-01", rate: 5 }, has: { rate: 9 }, replaces: true, edit: field({ rateAmount: "8" }), now: { rate: 8 } },
  plan: { form: () => <AdminPlans plans={[]} />, open: click("newPlan"), table: "plans", type: values({ code: "dukkan", name: "دكان", maxBranches: "2", priceMonthly: "9", currency: "USD" }), older: { code: "dukkan", price_monthly: 5 }, has: { price_monthly: 9 }, replaces: true, edit: values({ priceMonthly: "8" }), now: { price_monthly: 8 } },
};
const payrollRun: Case = { form: () => <RunCreate companyId={C} month="2026-12" branches={[{ value: A, label: "أ" }, { value: B, label: "ب" }]} />, table: "payroll_runs", type: field({ branch: A }), older: { month: "2026-12-01", branch_id: B, kind: "regular", status: "draft", number: "PR-1" }, has: { branch_id: A }, about: "2026-12 — ب" };
const start = (c: Case) => {
  const m = driveForm(c.form());
  c.open?.(m);
  const d = c.at ? c.at(m) : m;
  c.type(d);
  // a form that is emptied after a success asks for its element
  const submit = () => (c.at && c.at.name === "titled" ? d.submit() : (d.elements().find((e) => "onSubmit" in e.props)!.props.onSubmit as (e: unknown) => unknown)({ preventDefault() {}, currentTarget: { reset() {} } }));
  // a dialog shows what its manager hands it now
  const shown = () => (c.at ? c.at(m) : d).elements().find((e) => e.type === RecordedBefore && e.props.answer)?.props as { answer: ActionResult<unknown>; about?: string; use?: ReactElement<{ children: string; onClick: () => void }> } | undefined;
  const press = async (mode: typeof net.mode) => { net.mode = mode; await submit(); await wait(); return net.last as ActionResult<unknown> | undefined; };
  return { m, d, press, says: shown };
};
const ago = (min: number) => new Date(Date.now() - min * 60_000).toISOString();
const older = (c: Case) => { net.tables[c.table] = [{ id: "older", company_id: C, code: "C1", currency: "SDG", ...c.older, created_by: "me", created_at: ago(3), updated_by: "me", updated_at: ago(3) }]; };
beforeEach(() => { forget(); Object.assign(net, { mode: "ok", last: undefined, tables: {}, calls: [], said: [] }); net.kept.clear(); net.push.mockReset(); net.added.mockReset(); typed.clear(); });

/** what the notification centre says now (T014-2) */
const notes = () => visible(snapshot()).map((n) => n.text);
/** «مسجّل من قبل»: said by a note, in this form, or by the form that opened the dialog. */
const toldBefore = (m: Driven) => notes().some((x) => x === "recorded.before" || x === "recorded.addition") || m.elements().some((e) => e.props.children === "recorded.before" || e.props.children === "recorded.addition" || e.type === SavedBefore) || net.push.mock.calls.some(([to]) => String(to).includes("saved=again")) || net.added.mock.lastCall?.[1] === true;

// R42: the page lists the shell's branch only
it("a box or a warehouse added to another branch than the one listed: the success says where it is", async () => {
  const branches = [{ id: A, code: "A", nameAr: "أ", nameEn: null, isActive: true }, { id: B, code: "B", nameAr: "ب", nameEn: null, isActive: true }] as never;
  const told = async (form: ReactElement, what: "cash box" | "warehouse") => {
    const { m, press } = start({ ...cases[what], form: () => form });
    await press("ok");
    net.said.length = 0;
    m.elements();
    return net.said.filter((x) => (x as unknown[])[0] === "elsewhere");
  };
  const scope = (branchId: string) => ({ branchId, nameAr: "", nameEn: null, every: "company" as const, allHref: "/" });
  const cash = (listed: string) => <CashAccountsManager companyId={C} boxes={[]} branches={branches} canManage defaultBranchId={A} scope={scope(listed)} />;
  expect(await told(cash(A), "cash box")).toEqual([]);
  expect(await told(cash(B), "cash box")).toEqual([["elsewhere", { branch: "أ" }]]);
  const stores = (listed: string) => <WarehousesManager companyId={C} branches={branches} warehouses={[]} canManage current={listed} defaultBranch={A} />;
  expect(await told(stores(A), "warehouse")).toEqual([]);
  net.tables = {}; net.kept.clear();
  expect(await told(stores(B), "warehouse")).toEqual([["elsewhere", { branch: "أ" }]]);
});

describe("the answer was lost and the record is there: the same press makes no second one, and is a success that says so", () => {
  it.each(Object.entries(cases))("%s", async (_what, c) => {
    const { m, press, says } = start(c);
    await press("lost");
    await press("lost"); // and lost once more
    expect(net.tables[c.table]).toHaveLength(1);
    expect(toldBefore(m)).toBe(false);
    expect(await press("ok")).toMatchObject({ ok: true, data: { replayed: true } });
    expect(net.tables[c.table]).toHaveLength(1);
    expect(net.tables[c.table][0]).toMatchObject(c.has);
    expect(toldBefore(m)).toBe(true);
    expect(says()).toBeUndefined();
  });
});

describe("the answer was lost and he changed the form: the record made is named, nothing is recorded, and one more press records his", () => {
  it.each(Object.entries(cases))("%s", async (_what, c) => {
    const { d, press, says } = start(c);
    await press("lost");
    const first = { ...net.tables[c.table][0] };
    (c.edit ?? c.other)!(d);
    const res = await press("ok");
    expect(recordedIn(res)).toMatchObject({ id: c.table === "plans" ? "dukkan" : first.id, status: c.replaces ? "replaces" : "made" });
    expect(says()!.answer).toBe(res);
    if (c.about) expect(says()!.about ?? recordedIn(res)!.about).toBe(c.about);
    expect(net.tables[c.table]).toEqual([first]);
    expect(net.push).not.toHaveBeenCalled();
    expect(net.added).not.toHaveBeenCalled();
    expect(await press("ok")).toMatchObject({ ok: true });
    const rows = net.tables[c.table];
    expect(rows).toHaveLength(c.replaces ? 1 : 2);
    expect(rows.at(-1)).toMatchObject(c.now ?? {});
    if (!c.replaces) expect(rows[0]).toEqual(first);
  });
  it.each([["item", field({ nameAr: "قهوة" }), "S1"], ["branch", values({ nameAr: "كسلا" }), "KH"], ["warehouse", field({ nameAr: "x" }), "W1"], ["account", values({ nameAr: "x" }), "11"]] as const)("%s, changed under the same code: named, and told that another press cannot add it", async (what, edit, code) => {
    const { d, press } = start(cases[what]);
    await press("lost");
    edit(d);
    expect(recordedIn(await press("ok"))).toMatchObject({ status: "taken", label: code });
    expect(await press("ok")).toMatchObject({ ok: false, code: "DUPLICATE" });
    expect(net.tables[cases[what].table]).toHaveLength(1);
  });
});

describe("a second record is meant, with an older one of the same name: recorded with no question, his own content", () => {
  it.each(Object.entries(cases))("%s, whose first press never arrived", async (_what, c) => {
    older(c);
    const { m, d, press, says } = start(c);
    await press("never");
    let res = await press("ok");
    if (c.other) {
      // the database allows one of the name: refused as any other is, nothing said of a press of his
      expect(res).toMatchObject({ ok: false, code: "DUPLICATE" });
      expect(recordedIn(res)).toBeNull();
      expect(says()).toBeUndefined();
      expect(net.tables[c.table]).toHaveLength(1);
      c.other(d);
      res = await press("ok");
    }
    expect(res).toMatchObject({ ok: true });
    expect(res).not.toHaveProperty("data.replayed");
    const rows = net.tables[c.table];
    expect(rows).toHaveLength(c.replaces ? 1 : 2);
    expect(rows.at(-1)).toMatchObject(c.has);
    expect(toldBefore(m)).toBe(false);
  });
  it.each(Object.entries(cases).filter(([, c]) => c.open && !c.other && !c.replaces && c.table !== "item_categories"))("%s, an equal second one after a success: two records", async (_what, c) => {
    const { m, press } = start(c);
    expect(await press("ok")).toMatchObject({ ok: true });
    c.open!(m);
    c.type(c.at ? c.at(m) : m);
    expect(await press("ok")).toMatchObject({ ok: true });
    expect(net.tables[c.table]).toHaveLength(2);
    expect(toldBefore(m)).toBe(false);
  });
});

describe("what is said of a repeated press is said of that press alone", () => {
  it("a payslip addition: which one, and not as a success; an equal second one that IS recorded no longer shows it, so no third is added", async () => {
    const c = cases["payslip addition"];
    const { m, press } = start(c);
    const notice = () => m.elements().find((e) => e.props["data-testid"] === "run-notice");
    const tone = () => m.elements().find((e) => "tone" in e.props && (e.props.children as { props?: Row } | undefined)?.props?.["data-testid"] === "run-notice")?.props.tone;
    await press("lost");
    await press("ok");
    expect([notice()!.props.children, tone()]).toEqual(["recorded.addition", "info"]);
    expect(net.said).toContainEqual(["recorded.addition", { reason: "عيد", amount: expect.stringContaining("50") }]);
    c.open!(m); c.type(m);
    expect(await press("ok")).toMatchObject({ ok: true });
    expect(net.tables.payroll_adjustments).toHaveLength(2);
    expect(notice()).toBeUndefined();
  });
  it("an item saved again says «saved», not «not recorded again»", async () => {
    const detail = { id: id(30), code: "S", nameAr: "s", nameEn: null, categoryId: null, kind: "stock", baseUnitId: U, priceCurrency: "SDG", taxId: null, trackBatches: false, isWeighed: false, scaleCode: null, expiryAlertDays: null, minStock: null, isActive: true,
      units: [{ itemUnitId: id(31), unitId: U, factor: "1", isBase: true, barcodes: [] }], prices: [], branchPrices: [] } as never;
    push({ kind: "warning", text: "recorded.before", key: "saved" }); // what the page he came from said
    const f = driveForm(<ItemForm companyId={C} detail={detail} categories={[]} units={[{ id: U, nameAr: "حبة", nameEn: null, isActive: true, allowsFractions: false }] as never} priceLists={[]} taxes={[]} branches={[]} canManage canPrices costVisible={false} costLabels={{} as never} />);
    f.change("nameAr", "شاي");
    net.mode = "ok";
    await f.submit(); await wait();
    expect(net.last).toMatchObject({ ok: true });
    expect(toldBefore(f)).toBe(false);
    expect(notes()).toEqual(["saved"]);
  });
  it("the record's page: the address forgets ?saved=again at once, so the next save there or a reload does not say it; the rest of the address stays", () => {
    const replaceState = vi.fn(), location = window.location as unknown as Row;
    Object.assign(window.history, { replaceState }); Object.assign(location, { search: "?saved=again&similar=tax_number&branch=b", pathname: "/c/x" });
    driveForm(<SavedBefore />, { effects: true }).elements();
    expect(replaceState.mock.calls).toEqual([[null, "", "/c/x?branch=b"]]);
    location.search = "?saved=1";
    driveForm(<SavedBefore />, { effects: true }).elements();
    expect(replaceState).toHaveBeenCalledOnce();
    Object.assign(location, { search: "", pathname: "/c" });
  });
  it.each(["customer", "customer from the sale", "supplier"])("%s whose number another holds: the repeat says so without a name, and does not leave unseen", async (what) => {
    net.kept.clear();
    const warning = { code: "TAX_NUMBER_IN_USE", field: "tax_number" };
    const { m, d, press } = start(cases[what]);
    await press("lost");
    for (const k of net.kept.values()) (k.answer as Row).warnings = [warning];
    expect(await press("ok")).toMatchObject({ ok: true, data: { replayed: true } });
    if (what === "customer") return expect(net.push.mock.lastCall![0]).toContain("saved=again&similar=tax_number");
    const texts = JSON.stringify([...notes(), ...(what === "supplier" ? m : d).elements().map((e) => e.props.children)].filter((x) => typeof x === "string"));
    expect(texts).toContain("recorded.before");
    expect(texts).toContain(what === "supplier" ? "dupTaxSome" : "dup.someTax");
    expect(net.added).not.toHaveBeenCalled();
    expect(net.push).not.toHaveBeenCalled();
  });
});

describe("the two whose RPC takes no request id: a payroll run and an invite", () => {
  it("a run whose answer was lost: the same press names it and makes no second; it is one per month and branch", async () => {
    const { press, says } = start(payrollRun);
    await press("lost");
    const res = await press("ok");
    expect(recordedIn(res)).toMatchObject({ id: "payroll_runs-1", status: "taken" });
    expect(says()!.answer).toBe(res);
    expect(net.tables.payroll_runs).toHaveLength(1);
    expect(net.push).not.toHaveBeenCalled();
  });
  it("a run that never arrived, with an older one of another branch: that one is named as found, never as this press's, and one more press records his", async () => {
    older(payrollRun);
    const { press, says } = start(payrollRun);
    await press("never");
    const res = await press("ok");
    expect(recordedIn(res)).toMatchObject({ id: "older", status: "found" });
    expect(says()!.about ?? recordedIn(res)!.about).toBe(payrollRun.about);
    expect(net.tables.payroll_runs).toHaveLength(1);
    expect(await press("ok")).toMatchObject({ ok: true });
    expect(net.tables.payroll_runs.at(-1)).toMatchObject(payrollRun.has);
  });
  it("an invite: the same press gets a new link of the same invite; another role is asked about", async () => {
    const c: Case = { form: () => <MembersManager companyId={C} companyName="c" currentUserId="u" members={[]} branches={[]} />, table: "company_members", type: values({ email: "a@example.com", role: "cashier" }), older: {}, has: {} };
    const { press } = start(c);
    await press("lost");
    expect(await press("ok")).toMatchObject({ ok: true, data: { invite_token: "new-link" } });
    net.tables = {};
    const changed = start(c);
    await changed.press("lost");
    typed.set("role", "accountant");
    expect(recordedIn(await changed.press("ok"))).toMatchObject({ status: "taken", label: "a@example.com" });
    expect(net.tables.company_members).toHaveLength(1);
    // an older invite of the same address for another role is not this press's: no link of it is given
    older({ ...c, older: { invited_email: "a@example.com", role: "cashier", status: "invited" } });
    const second = start(c);
    typed.set("role", "accountant");
    await second.press("never");
    expect(recordedIn(await second.press("ok"))).toMatchObject({ status: "taken", of: "cashier" });
  });
  it("an older invite of the same address and role for another branch: named, its link never given; the same branches give it", async () => {
    const c: Case = { form: () => <MembersManager companyId={C} companyName="c" currentUserId="u" members={[]} branches={[]} />, table: "company_members", type: values({ email: "a@example.com", role: "cashier", "all:branchIds": A }), older: { invited_email: "a@example.com", role: "cashier", status: "invited" }, has: {} };
    for (const [branches, given] of [[[B], false], [[A, B], false], [[], false], [[A], true]] as const) {
      older(c);
      net.tables.member_branches = branches.map((b) => ({ company_id: C, member_id: "older", branch_id: b }));
      const { press } = start(c);
      await press("never");
      const res = await press("ok");
      if (given) expect(res).toMatchObject({ ok: true, data: { invite_token: "new-link" } });
      else expect(recordedIn(res), branches.join()).toMatchObject({ id: "older", status: "taken" });
    }
  });
});

describe("what stands where the press would go", () => {
  it.each(["branch", "warehouse"] as const)("a %s code is compared to the letter, as its RPC does: another case can be added", async (what) => {
    const c = cases[what];
    const small = { ...c, type: what === "branch" ? values({ code: "kh", nameAr: "x" }) : field({ code: "w1", nameAr: "x" }) };
    const { d, press } = start(small);
    await press("lost");
    c.type(d);
    expect(recordedIn(await press("ok"))).toMatchObject({ status: "made" });
    expect(await press("ok")).toMatchObject({ ok: true });
    expect(net.tables[c.table]).toHaveLength(2);
  });
  it("a salary component changed to another after a lost answer: the first is named, and nothing is paid twice unseen", async () => {
    const { d, press, says } = start(cases["salary component"]);
    await press("lost");
    d.change("component", K2);
    expect(recordedIn(await press("ok"))).toMatchObject({ status: "made", of: K1 });
    expect(says()!.about).toBe("سكن");
    expect(net.tables.employee_components).toHaveLength(1);
    expect(await press("ok")).toMatchObject({ ok: true });
    expect(net.tables.employee_components.map((x) => x.component_id)).toEqual([K1, K2]);
  });
  it("his own addition to a payslip is known by its own id, not the run's: an equal second one is recorded without a question", async () => {
    const c = cases["payslip addition"];
    const { d, press } = start(c);
    await press("ok");
    click("adjust")(d); c.type(d);
    await press("never");
    expect(await press("ok")).toMatchObject({ ok: true });
    expect(net.tables.payroll_adjustments).toHaveLength(2);
  });
  it("an issue reason says nothing of a receipt reason of the same name", async () => {
    older({ ...cases["voucher reason"], older: { name_ar: "تلف", direction: "receipt" } });
    const { press } = start(cases["voucher reason"]);
    await press("never");
    expect(await press("ok")).toMatchObject({ ok: true });
    expect(net.tables.stock_voucher_reasons).toHaveLength(2);
  });
  it("a plan or a payment method on the admin's list is not taken for the one a lost press made", async () => {
    older(cases.plan);
    const plan = start({ ...cases.plan, form: () => <AdminPlans plans={[{ code: "dukkan", priceMonthly: 5, priceYearly: null, extraBranchMonthly: null, extraUserMonthly: null, maxBranches: 1, maxUsers: null, maxTerminals: null, currency: "USD" }] as never} /> });
    await plan.press("never");
    typed.set("priceMonthly", "8");
    expect(await plan.press("ok")).toMatchObject({ ok: true });
    older(cases["payment method"]);
    const method = start({ ...cases["payment method"], form: () => <AdminMethods methods={[{ id: "older" }] as never} /> });
    await method.press("never");
    expect(await method.press("ok")).toMatchObject({ ok: true });
    expect(net.tables.methods).toHaveLength(2);
  });
});

describe("«use the recorded one» in the quick adds", () => {
  it.each([["customer from the sale", "quick.useFound"], ["supplier from the invoice", "quickUse"]])("%s: the row chosen is the stored one's own, his phone and not the one typed", async (what, label) => {
    const c = cases[what];
    const { d, press, says } = start(c);
    await press("lost");
    c.edit!(d);
    await press("ok");
    const use = says()!.use!.props;
    expect(use.children).toBe(label);
    use.onClick();
    expect(net.added.mock.lastCall![0]).toMatchObject({ id: `${c.table}-1`, phone: c.about });
    expect(says()).toBeUndefined();
  });
});
