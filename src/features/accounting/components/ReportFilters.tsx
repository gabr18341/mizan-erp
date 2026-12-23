import { useLocale, useTranslations } from "next-intl";
import type { ReactNode } from "react";
import { PrintAction } from "@/components/ui/PrintAction";
import { SearchSelectField } from "@/components/ui/SearchSelectField";
import type { AccountRow, ReportFilters as Filters, ReportKind } from "@/types/accounting";
import type { BranchRow } from "@/types/platform";
import { accountOptions } from "./account-options";

type Branch = Pick<BranchRow, "id" | "nameAr" | "nameEn">;

/**
 * Report filters as a plain GET form (works before JavaScript loads; the URL is the state, so a report can be
 * bookmarked or shared). The export link carries the same query to the Route Handler.
 */
export function ReportFilters({ kind, companyId, filters, branches, accounts, exportHref }: {
  kind: ReportKind; companyId: string; filters: Filters; branches: Branch[]; accounts: AccountRow[]; exportHref: string;
}) {
  const t = useTranslations("accounting.reports");
  const types = useTranslations("accounting.type");
  const locale = useLocale();
  const statement = kind === "trial-balance" || kind === "income-statement" || kind === "balance-sheet";
  const ledgerAccounts = accounts.filter((a) => !a.isGroup);
  const branchParam = filters.branchIds?.[0] ?? "";
  const id = (k: string) => `rf-${k}`;
  return (
    <form method="get" className="mz-card mz-no-print" action={`/${companyId}/accounting/reports/${kind}`}>
      <div className="mz-filters">
        {kind === "balance-sheet" || kind === "interbranch" ? (
          <Field id={id("as_of")} label={t("asOf")}>
            <input id={id("as_of")} name="as_of" type="date" dir="ltr" className="mz-field__input" defaultValue={filters.asOf ?? ""} />
          </Field>
        ) : (
          <>
            <Field id={id("from")} label={t("from")}>
              <input id={id("from")} name="from" type="date" dir="ltr" className="mz-field__input" defaultValue={filters.from ?? ""} />
            </Field>
            <Field id={id("to")} label={t("to")}>
              <input id={id("to")} name="to" type="date" dir="ltr" className="mz-field__input" defaultValue={filters.to ?? ""} />
            </Field>
          </>
        )}
        <SearchSelectField label={t("branch")} name="branch" defaultValue={branchParam} placeholder={t("allBranches")} clearable
          options={[
            ...branches.map((b) => ({ value: b.id, label: locale === "en" && b.nameEn ? b.nameEn : b.nameAr })),
            // a branch in the URL that is not in the list (another company's, a stale link) is shown as itself, not as «all branches»
            ...(branchParam && !branches.some((b) => b.id === branchParam) ? [{ value: branchParam, label: branchParam }] : []),
          ]} />
        {statement ? (
          <Field id={id("level")} label={t("level")}>
            <select id={id("level")} name="level" className="mz-field__input" defaultValue={filters.level ? String(filters.level) : ""}>
              <option value="">{t("allLevels")}</option>
              {[1, 2, 3, 4].map((l) => <option key={l} value={l}>{l}</option>)}
            </select>
          </Field>
        ) : null}
        {kind === "general-ledger" ? (
          <SearchSelectField label={t("account")} name="account" defaultValue={filters.accountId ?? ""} placeholder={t("chooseAccount")} required limit={400}
            options={accountOptions(ledgerAccounts, { locale, typeName: (k) => types(k) })} />
        ) : null}
        {statement ? (
          <label className="mz-check">
            <input type="checkbox" name="by_branch" value="1" defaultChecked={!!filters.byBranch} />
            <span>{t("byBranch")}</span>
          </label>
        ) : null}
      </div>
      <div className="mz-row" style={{ marginBlockStart: "var(--space-4)" }}>
        <button type="submit" className="mz-btn mz-btn--primary">{t("show")}</button>
        <a className="mz-btn" href={exportHref} download>{t("exportCsv")}</a>
        <PrintAction label={t("print")} />
      </div>
    </form>
  );
}

function Field({ id, label, children }: { id: string; label: string; children: ReactNode }) {
  return (
    <div className="mz-field">
      <label htmlFor={id} className="mz-field__label">{label}</label>
      {children}
    </div>
  );
}
