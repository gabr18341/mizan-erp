// T013 PR 4b: an expense of an import recorded from the distribution window or from the report: paid from a box (an expense voucher), or owed to a supplier (his bill, IEX).
import type { Basis } from "./distributions";
import type { Currency } from "./purchases";

export type ImportAccount = { id: string; code: string; nameAr: string; nameEn: string | null; basis: Basis; /** of the customs: no service tax on it */ customs: boolean };
/** What the form chooses from. */
export type NewExpenseForm = {
  accounts: ImportAccount[]; boxes: { id: string; name: string; currency: Currency; branchId: string }[];
  suppliers: { id: string; name: string; currency: Currency; termsDays: number | null }[];
  /** the company's standard tax, in percent; null: none */ taxPercent: string | null; usdRate: string | null; today: string;
};
/** What import_expense_post answers. */
export type NewExpenseAnswer = {
  document: { type: "voucher" | "purchase_expense"; id: string; number: string; status: string }; entry_id: string; journal_line_id: string; date: string; currency: Currency; exchange_rate: number;
  /** pounds on its account */ amount: number; /** pounds */ tax: number; /** a bill: what the supplier is owed, in his currency */ owed?: number; due_date?: string | null; replayed?: true;
};

/** A document of the expenses a distribution used. `paid`: null = this member may not know. */
export type ExpenseDoc = { type: "voucher" | "purchase_expense"; id: string; number: string; status: string; paid: boolean | null };

/** A supplier's bill for a service of an import, for its page. Amounts in its currency; `*Base` in pounds. */
export type ExpenseBill = {
  id: string; number: string; status: "posted" | "cancelled"; branchId: string; supplierId: string; supplierName: string; supplierTermsDays: number | null;
  account: { code: string; nameAr: string; nameEn: string | null }; currency: Currency; amount: number; tax: number; exchangeRate: number; amountBase: number; taxBase: number;
  date: string; documentDate: string | null; dueDate: string | null; knownDueDate: string | null; reference: string | null; description: string | null; hasAttachment: boolean; entryId: string;
  cancelDate: string | null; cancelReason: string | null; /** the request that cancelled it */ cancelRequestId: string | null;
  /** the payments that name it; null: this member may not read them */ payments: { id: string; number: string; date: string; amount: number }[] | null;
};
