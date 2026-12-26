import fs from "node:fs";
import path from "node:path";
import { createTranslator } from "next-intl";
import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { LABEL_COLUMN, auditLine, auditRefs, lineText, operationOf, refKey } from "../operations";
import type { AuditNames, Words } from "../operations";

// What a line of the log says, and what it never says (T014-5). The shapes are the ones audit_log_list gives (supabase/tests/t14_audit).
const words = (messages: object, locale: string, namespace: string) => createTranslator({ locale, messages: messages as never, namespace: namespace as never }) as unknown as Words;
const line = (o: object, labels: Record<string, string> = {}, more: Partial<AuditNames> & { locale?: "ar" | "en" } = {}) => {
  const m = more.locale === "en" ? en : ar, l = more.locale ?? "ar";
  return auditLine(operationOf({ id: 1, occurred_at: "2026-12-26T10:00:00Z", ...o }), { labels: new Map(Object.entries(labels)), rates: new Map(), ...more }, words(m, l, "auditLog"), words(m, l, "roles"),
    (id) => ({ m1: "owner@example.test", m2: "till@example.test" })[id] ?? null);
};
const facts = (l: ReturnType<typeof line>) => l.facts.map((f) => `${f.label}: ${f.before === undefined ? "" : `${f.before} ← `}${f.value}`);
const PAY = { action: "supplier_payment_post", table_name: "vouchers", record_id: "v1", document_number: "PAY-MAIN-000041", data: { supplier_id: "s1", amount: 9000, discount_earned: 0, surplus_confirmed: true, currency: "SDG" },
  new_data: { type: "payment", party_type: "supplier", party_id: "s1", status: "posted" }, notes: [{ action: "negative_cash_confirmed", data: { cash_account_name: "الخزينة الرئيسية" } }], approved_by: "m1" };

describe("a line", () => {
  it("an event: the document and the party with their pages, its figures, its notes", () => {
    const l = line(PAY, { "vouchers:v1": "PAY-MAIN-000041", "suppliers:s1": "مورد تجريبي" });
    expect(lineText(l)).toBe("سداد بالسند PAY-MAIN-000041 للمورد مورد تجريبي");
    expect(l.title.filter((p) => p.path).map((p) => [p.text, p.path])).toEqual([["PAY-MAIN-000041", "purchases/payments/v1"], ["مورد تجريبي", "purchases/suppliers/s1"]]);
    expect(facts(l)).toEqual(["المبلغ: 9,000 ج.س"]);
    expect(l.notes.map((n) => n.map((p) => p.text).join(""))).toEqual(["بموافقة owner@example.test", "تأكيد نزول «الخزينة الرئيسية» تحت الصفر", "تأكيد أن ما زاد عما علينا للمورد دفعة مقدمة"]);
    expect(lineText(line(PAY, { "vouchers:v1": "x", "suppliers:s1": "Sample supplier" }, { locale: "en" }))).toBe("Supplier payment, voucher PAY-MAIN-000041 – supplier Sample supplier");
  });
  it("a change: before and after in words; three at most, the rest counted", () => {
    const l = line({ action: "update", table_name: "customers", record_id: "c1", old_data: { name: "بقالة", credit_limit: 100000, payment_terms_days: 15, is_active: true, currency: "SDG", price_list_id: "p1", tax_number: "1", updated_at: "a" },
      new_data: { name: "بقالة", credit_limit: 250000, payment_terms_days: 30, is_active: false, currency: "SDG", price_list_id: "p2", tax_number: "2", updated_at: "b" } }, { "customers:c1": "بقالة", "price_lists:p1": "تجزئة", "price_lists:p2": "جملة" });
    expect(lineText(l)).toBe("تعديل العميل بقالة");
    expect(facts(l)).toEqual(["حد الدين: 100,000 ج.س ← 250,000 ج.س", "مهلة السداد (يوم): 15 ← 30", "القائمة: تجزئة ← جملة"]);
    expect(l.more).toBe(2); // the state, and the tax number, which has no word here
  });
  it("a name changed is told by the name it had; an addition is its name alone", () => {
    const l = line({ action: "update", table_name: "items", record_id: "i1", old_data: { name_ar: "سكر" }, new_data: { name_ar: "سكر ناعم" }, also: [{ action: "update", table_name: "item_prices", record_id: "ip", old_data: { price: 100 }, new_data: { price: 120 } }] }, { "items:i1": "سكر ناعم", "item_prices:ip": "ip" });
    expect([lineText(l), ...facts(l)]).toEqual(["تعديل الصنف سكر", "الاسم: سكر ← سكر ناعم", "السعر: 100 ج.س ← 120 ج.س"]);
    expect(line({ action: "insert", table_name: "customers", record_id: "c1", new_data: { name: "بقالة", credit_limit: 5 } }, { "customers:c1": "بقالة" })).toMatchObject({ facts: [], more: 0 });
  });
  it("money in the document's currency, a zero left out, a total that changed in a draft", () => {
    expect(facts(line({ action: "purchase_invoice_post", table_name: "purchase_invoices", record_id: "p1", document_number: "PUR-1", data: { total: 100, balance_due: 0, currency: "USD" } }, { "purchase_invoices:p1": "PUR-1" }))).toEqual(["الإجمالي: 100.00 $", "الباقي: 0.00 $"]);
    const l = line({ action: "sales_invoice_save_draft", table_name: "sales_invoices", record_id: "s1", data: {}, old_data: { total: 1000, currency: "SDG" }, new_data: { total: 1500, currency: "SDG" } }, { "sales_invoices:s1": "" });
    expect([lineText(l), ...facts(l)]).toEqual(["حفظ مسودة فاتورة مبيعات", "الإجمالي: 1,000 ج.س ← 1,500 ج.س"]);
    expect(l.title, "a draft has no number: its sentence opens it").toEqual([{ text: "حفظ مسودة فاتورة مبيعات", path: "sales/invoices/s1" }]);
  });
  it("a price changed: of which item, in which list", () => {
    const l = line({ action: "update", table_name: "item_prices", record_id: "p", old_data: { price: 118000, item_id: "i", price_list_id: "l" }, new_data: { price: 124000, item_id: "i", price_list_id: "l" } }, { "item_prices:p": "p", "items:i": "سكر", "price_lists:l": "جملة" });
    expect([lineText(l), ...facts(l)]).toEqual(["تعديل سعر البيع للصنف سكر", "السعر: 118,000 ج.س ← 124,000 ج.س", "القائمة: جملة"]);
  });
  it("a role's permission, a dollar rate against the one before, a shift's difference, an entry cancelled with its reason", () => {
    const l = line({ action: "update", table_name: "company_role_overrides", record_id: null, old_data: { role_code: "accountant", permission: "inventory.cost.view", granted: true }, new_data: { role_code: "accountant", permission: "inventory.cost.view", granted: false } },
      {}, { permission: (c) => (c === "inventory.cost.view" ? "رؤية التكلفة" : null) });
    expect([lineText(l), ...facts(l)]).toEqual(["تعديل صلاحيات دور محاسب", "رؤية التكلفة: ممنوحة ← ممنوعة"]);
    expect(facts(line({ action: "insert", table_name: "exchange_rates", record_id: "r2", new_data: { rate: 2700, currency: "USD" } }, { "exchange_rates:r2": "r2" }, { rates: new Map([["r2", "2650.00000000"]]) }))).toEqual(["السعر: 2,650 ← 2,700"]);
    expect(facts(line({ action: "pos_shift_close", table_name: "pos_shifts", record_id: "x", data: { expected_cash: 412000, counted_cash: 410500 } }, { "pos_shifts:x": "x" }))).toEqual(["المتوقع: 412,000 ج.س", "المعدود: 410,500 ج.س", "الفرق: -1,500 ج.س"]);
    const v = line({ action: "cancel", table_name: "vouchers", record_id: "v", document_number: "PAY-1", data: { reason: "مبلغ مكرر" }, new_data: { type: "payment" } }, { "vouchers:v": "PAY-1" });
    expect([lineText(v), ...facts(v)]).toEqual(["إلغاء سند الصرف PAY-1", "السبب: مبلغ مكرر"]);
  });
  it("an upload of a till: no sale speaks for the others", () => {
    const l = line({ action: "sales_invoice_post", table_name: "sales_invoices", record_id: "a", document_number: "POS-1", data: { total: 1200, customer_id: "c1" }, documents_count: 7, new_data: { customer_id: "c1" }, documents: [{ action: "sales_invoice_post", table_name: "sales_invoices", record_id: "b", document_number: "POS-2" }] }, { "sales_invoices:a": "POS-1", "sales_invoices:b": "POS-2", "customers:c1": "بقالة" });
    expect([l.title, l.facts]).toEqual([[{ text: "رفع مستندات من نقطة البيع" }], []]);
    expect([l.documents, l.documentsMore]).toEqual([[{ text: "POS-1", ltr: true, path: "sales/invoices/a" }, { text: "POS-2", ltr: true, path: "sales/invoices/b" }], 6]);
  });
});

describe("what a line never says", () => {
  it("of a record the reader cannot read: the sentence and the number, with no name, figure, party or page", () => {
    const l = line(PAY);
    expect(l).toMatchObject({ title: [{ text: "سداد بالسند " }, { text: "PAY-MAIN-000041", ltr: true }], facts: [], more: 0 });
    const c = line({ action: "update", table_name: "customers", record_id: "c1", old_data: { name: "سري", credit_limit: 1 }, new_data: { name: "سري", credit_limit: 2 } });
    expect(JSON.stringify(c)).toBe(JSON.stringify({ id: 1, title: [{ text: "تعديل العميل" }], facts: [], more: 0, notes: [], documents: [], documentsMore: 0 }));
  });
  it("a raw code, an id, or the values of an employee's papers", () => {
    const id = "6f1d1c52-0000-4000-8000-000000000001";
    const l = line({ action: "update", table_name: "employees", record_id: "e", old_data: { status: "active", branch_id: id }, new_data: { status: "on_the_moon", branch_id: null } }, { "employees:e": "موظف" });
    expect(JSON.stringify(l)).not.toMatch(/on_the_moon|6f1d1c52/);
    const p = line({ action: "update", table_name: "employee_identity", record_id: "x", old_data: { id_number: "A1" }, new_data: { id_number: "B2", employee_id: "e" } }, { "employees:e": "موظف" });
    expect([lineText(p), p.facts, p.more]).toEqual(["تعديل وثيقة الهوية للموظف موظف", [{ label: "", value: "تغيّرت البيانات" }], 0]);
    expect(lineText(line({ action: "some_new_event", table_name: "some_table" }))).toBe("عملية أخرى");
  });
  it("asks for every record it may name, and only of tables it may read by id", () => {
    const refs = auditRefs([operationOf({ id: 1, occurred_at: "x", ...PAY, documents: [{ action: "a", table_name: "journal_lines", record_id: "zz" }] })]);
    expect(refs.map((r) => refKey(r.table, r.id)).sort()).toEqual(["suppliers:s1", "vouchers:v1"]);
  });
});

describe("the words", () => {
  const dir = path.join(process.cwd(), "supabase", "migrations");
  const sql = fs.readdirSync(dir).filter((f) => f.endsWith(".sql")).map((f) => fs.readFileSync(path.join(dir, f), "utf8").replace(/--[^\n]*/g, "")).join("\n");
  const events = new Set([...sql.matchAll(/private\.audit_event\(\s*[^,]+,\s*((?:case[\s\S]*?end)|'[a-z_]+')/g)].flatMap((m) => [...m[1]!.replace(/when[^']*'import'/g, "").matchAll(/'([a-z_]+)'/g)].map((x) => x[1]!)));
  // said on the line of the operation they belong to, or of the platform itself: no company's log lists them
  const NO_SENTENCE = ["negative_cash_confirmed", "approval_used", "approval_issued", "sync_issue_superseded", "payroll_advance_convert", "attendance_import_rows", "payment_method_upsert", "plan_upsert", "platform_settings_set"];
  const KEY: Record<string, string[]> = { post: ["voucher_post", "entry_post"], cancel: ["voucher_cancel"], reverse: ["entry_reverse"] };

  it("every event a migration writes has a sentence in both languages", () => {
    expect(events.size).toBeGreaterThan(100);
    for (const m of [ar, en]) expect([...events].filter((e) => !NO_SENTENCE.includes(e)).flatMap((e) => KEY[e] ?? [e]).filter((e) => !(e in m.auditLog.event))).toEqual([]);
  });
  it("every table that can lead a line (c_main of audit_log_list) has its noun, and no other has", () => {
    const main = [...(/c_main constant text\[\] := array\[([\s\S]*?)\];/.exec(sql)![1]!).matchAll(/'([a-z_]+)'/g)].map((x) => x[1]!).sort();
    for (const m of [ar, en]) expect(Object.keys(m.auditLog.noun).sort()).toEqual(main);
  });
  it("both languages have the same words, and a table that is read has a column to read", () => {
    const keys = (o: object, p = ""): string[] => Object.entries(o).flatMap(([k, v]) => (typeof v === "object" ? keys(v as object, `${p}${k}.`) : [`${p}${k}`]));
    expect(keys(ar.auditLog)).toEqual(keys(en.auditLog));
    expect(Object.keys(LABEL_COLUMN).filter((t) => !new RegExp(`create table (if not exists )?public\\.${t}\\b`).test(sql))).toEqual([]);
  });
});
