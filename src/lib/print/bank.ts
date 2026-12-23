// A bank account the company prints under its invoices and quotes (T009, companies.settings.print_bank_accounts), as rows for the paper: a label and its
// value, a value that is not there has no row. Pure.
import type { PrintBankAccount } from "@/types/share";

export type BankLabels = { bank: string; holder: string; number: string; iban: string };

export function bankTerms(a: PrintBankAccount, w: BankLabels): { term: string; value: string; ltr: boolean }[] {
  return [
    { term: w.bank, value: a.bank_name, ltr: false }, { term: w.holder, value: a.account_name, ltr: false },
    { term: w.number, value: a.account_no, ltr: true }, { term: w.iban, value: (a.iban ?? "").replace(/(.{4})(?=.)/g, "$1 "), ltr: true },
  ].filter((r) => typeof r.value === "string" && r.value.trim() !== "");
}
