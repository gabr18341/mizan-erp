// The options of an account picker (SearchSelect): the name as the label, the account number as the searchable code, the other
// language's name as a hidden keyword, and the account type as the group heading. Pure, so it is tested without a browser.
import type { SelectOption } from "@/components/ui/search-select-model";
import type { AccountRow, AccountType } from "@/types/accounting";

type Account = Pick<AccountRow, "id" | "code" | "nameAr" | "nameEn" | "type"> & Partial<Pick<AccountRow, "currency" | "isControl">>;

/** The account's name in the page language (English only when it has one). */
export function accountName(a: Pick<AccountRow, "nameAr" | "nameEn">, locale: string): string {
  return locale === "en" && a.nameEn ? a.nameEn : a.nameAr;
}

export function accountOptions(accounts: readonly Account[], opts: {
  locale: string;
  /** The group heading of a type («الأصول»…); leave out for a flat list. */
  typeName?: (type: AccountType) => string;
  /** Control accounts are listed but cannot be chosen (journal lines). */
  disableControl?: boolean;
  /** Added after a control account's name («— حساب رقابي»). */
  controlTag?: string;
  /** Adds « (USD)» after a USD account's name. */
  showCurrency?: boolean;
}): SelectOption[] {
  return accounts.map((a) => {
    const name = accountName(a, opts.locale);
    const other = opts.locale === "en" ? a.nameAr : a.nameEn ?? "";
    const usd = opts.showCurrency && a.currency === "USD" ? " (USD)" : "";
    const control = opts.controlTag && a.isControl ? ` — ${opts.controlTag}` : "";
    const option: SelectOption = { value: a.id, label: `${name}${usd}${control}`, hint: a.code };
    if (other && other !== name) option.keywords = other;
    if (opts.typeName) option.group = opts.typeName(a.type);
    if (opts.disableControl && a.isControl) option.disabled = true;
    return option;
  });
}
