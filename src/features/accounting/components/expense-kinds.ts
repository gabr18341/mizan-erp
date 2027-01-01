import type { AccountRow } from "@/types/accounting";

/**
 * Merchant words for the expense accounts of the owner-approved chart («كهرباء» rather than «الكهرباء والمياه»).
 * Accounts without a word here are shown by their own name. The wages kind is 5214 (cash wages, an ordinary account);
 * 5211 is the payroll system account and is refused by voucher_save_draft as an expense category.
 */
const KINDS: [code: string, kind: string][] = [
  ["5221", "rent"],
  ["5222", "electricity"],
  ["5224", "fuel"],
  ["5313", "transport"],
  ["5223", "telecom"],
  ["5225", "maintenance"],
  ["5229", "cleaning"],
  ["5226", "stationery"],
  ["5227", "fees"],
  ["5228", "bank"],
  ["5311", "advertising"],
  ["5214", "salaries"],
  ["5212", "allowances"],
  ["5312", "commissions"],
];
export const EXPENSE_KIND_BY_CODE: Record<string, string> = Object.fromEntries(KINDS);

/**
 * The expense types a merchant picks from: active expense leaves, without cost of sales (51), depreciation (54) and any
 * system account (rounding, exchange losses, cash over/short, payroll salaries 5211...): voucher_save_draft
 * refuses those as a category (final review S2). UX only: the RPC decides what an expense may be booked to.
 * `costView`: with it the accounts of import expenses too, after the rest; what they hold is a cost, so without it the list is as it was (T013).
 */
export function merchantExpenseAccounts(accounts: AccountRow[], costView = false): AccountRow[] {
  const list = accounts.filter(
    (a) =>
      a.type === "expense" && !a.isGroup && a.isActive &&
      !a.code.startsWith("51") && !a.code.startsWith("54") &&
      a.systemKey === null && !a.importBasis,
  );
  const imports = costView ? accounts.filter((a) => a.isActive && a.importBasis).sort((x, y) => x.code.localeCompare(y.code)) : [];
  // Known merchant words first, in the order above, then the rest by code.
  const order = KINDS.map(([code]) => code);
  const rank = (a: AccountRow) => (order.includes(a.code) ? order.indexOf(a.code) : order.length);
  return [...list.sort((x, y) => rank(x) - rank(y) || x.code.localeCompare(y.code)), ...imports];
}

/** The label of an expense account: the merchant word when there is one, else the account's name. */
export function expenseLabel(a: AccountRow | undefined, t: (key: string) => string, locale: string): string {
  if (!a) return "";
  const kind = EXPENSE_KIND_BY_CODE[a.code];
  if (kind) return t(`kinds.${kind}`);
  return locale === "en" && a.nameEn ? a.nameEn : a.nameAr;
}
