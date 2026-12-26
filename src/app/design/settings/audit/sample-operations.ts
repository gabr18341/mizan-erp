import { operationOf } from "@/features/audit/operations";
import type { AuditNames } from "@/features/audit/operations";

// Invented operations in the shape audit_log_list {"view": "operations"} gives (supabase/tests/t14_audit).
let n = 0;
const op = (at: string, who: string, action: string, table: string, more: object = {}) =>
  operationOf({ id: ++n, occurred_at: `2026-12-${at}:00+02:00`, user_id: who, member_id: who, action, table_name: table, record_id: `r${n}`, ...more });

export const sampleAuditPeople = {
  byMember: {},
  byUser: {
    acc: { email: "accountant@example.test", role: "accountant" }, own: { email: "owner@example.test", role: "owner" }, sto: { email: "store@example.test", role: "storekeeper" },
    csh: { email: null, role: "cashier" },
  } as Record<string, { email: string | null; role: string }>,
};

export const sampleOperations = [
  op("26T16:42", "acc", "supplier_payment_post", "vouchers", { document_number: "PAY-MAIN-000041", data: { supplier_id: "sup", amount: 9000, surplus_confirmed: true, currency: "SDG" }, new_data: { type: "payment", party_type: "supplier", party_id: "sup" },
    notes: [{ action: "negative_cash_confirmed", data: { cash_account_name: "الخزينة الرئيسية" } }] }),
  op("26T15:18", "acc", "purchase_invoice_post", "purchase_invoices", { document_number: "PUR-MAIN-000117", data: { supplier_id: "sup", total: 1250000, balance_due: 1000000, currency: "SDG" } }),
  op("26T14:05", "own", "update", "customers", { old_data: { name: "بقالة تجريبية", credit_limit: 100000, payment_terms_days: 15 }, new_data: { name: "بقالة تجريبية", credit_limit: 250000, payment_terms_days: 30 } }),
  op("26T13:31", "acc", "sales_invoice_post", "sales_invoices", { document_number: "INV-MAIN-000386", approved_by: "own", data: { customer_id: "cus", total: 84500, balance_due: 34500, currency: "SDG" } }),
  op("26T12:10", "csh", "sales_invoice_post", "sales_invoices", { document_number: "POS-02-000871", data: { total: 1200 }, documents_count: 7,
    documents: [872, 873, 874, 875, 876].map((x) => ({ action: "sales_invoice_post", table_name: "sales_invoices", record_id: `p${x}`, document_number: `POS-02-000${x}` })) }),
  op("26T11:20", "sto", "stock_count_post", "stock_counts", { document_number: "CNT-MAIN-000009", data: { counted: 212, adjusted: 7 } }),
  op("26T10:02", "own", "update", "item_prices", { old_data: { price: 118000, item_id: "itm", price_list_id: "lst" }, new_data: { price: 124000, item_id: "itm", price_list_id: "lst" } }),
  op("25T21:47", "csh", "pos_shift_close", "pos_shifts", { data: { expected_cash: 412000, counted_cash: 410500 } }),
  op("25T17:12", "acc", "cancel", "vouchers", { document_number: "PAY-MAIN-000038", data: { reason: "مبلغ مكرر" }, new_data: { type: "payment", amount: 45000 } }),
  op("25T12:30", "own", "update", "company_role_overrides", { record_id: null, old_data: { role_code: "storekeeper", permission: "inventory.cost.view", granted: true }, new_data: { role_code: "storekeeper", permission: "inventory.cost.view", granted: false } }),
  op("25T09:15", "own", "insert", "exchange_rates", { new_data: { rate: 2700, currency: "USD" } }),
  // two that this reader may not open: another branch's return, and a customer he does not see
  op("25T08:40", "acc", "sales_return_post", "sales_returns", { record_id: "other", document_number: "RET-KH-000012", data: { customer_id: "x", total: 5000 } }),
  op("25T08:05", "acc", "update", "customers", { record_id: "hidden", old_data: { name: "—", credit_limit: 1 }, new_data: { name: "—", credit_limit: 2 } }),
];

const own = sampleOperations.filter((o) => o.recordId && o.recordId !== "other" && o.recordId !== "hidden");
export const sampleAuditNames: AuditNames = {
  labels: new Map([
    ...own.map((o): [string, string] => [`${o.table}:${o.recordId}`, o.table === "customers" ? "بقالة تجريبية" : o.number ?? ""]),
    ...[872, 873, 874, 875, 876].map((x): [string, string] => [`sales_invoices:p${x}`, `POS-02-000${x}`]),
    ["suppliers:sup", "مورد تجريبي"], ["customers:cus", "بقالة تجريبية"], ["items:itm", "سكر 50 كجم"], ["price_lists:lst", "جملة"],
  ]),
  rates: new Map([[sampleOperations.find((o) => o.table === "exchange_rates")!.recordId!, "2650"]]),
};
