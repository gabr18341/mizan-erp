import { useLocale, useTranslations } from "next-intl";
import Link from "next/link";
import type { ReactNode } from "react";
import { Amount } from "@/components/ui/Amount";
import { Banner } from "@/components/ui/Banner";
import { Card } from "@/components/ui/Card";
import type {
  BranchBreakdown,
  CashReport,
  FxReport,
  LedgerReport,
  ReportKind,
  StatementReport,
  StatementRow,
  TaxReport,
} from "@/types/accounting";
import { fmt, fmtDate } from "./format";
import { OpeningWarning } from "./OpeningWarning";

const n = (v: unknown) => (v === undefined || v === null ? "0" : String(v));
/** A ledger figure without the currency code (the report is in SDG, said once in the title row); zero reads "—". */
const A = ({ v }: { v: unknown }) => {
  const s = n(v);
  if (s === "" || Number(s) === 0) return <span className="mz-meta" aria-label="0">—</span>;
  return <bdi className="mz-amount" dir="ltr">{fmt(s)}</bdi>;
};
const Num = ({ v }: { v: unknown }) => <td className="mz-num"><A v={v} /></td>;

/** One accounting report (Task 7 result shapes) as a ledger table, with totals, warnings and the per-branch breakdown. */
export function ReportView({ kind, data, companyId, nextHref }: {
  kind: ReportKind;
  data: unknown;
  companyId: string;
  /** General ledger: link to the next page, when there is one. */
  nextHref?: string | null;
}) {
  switch (kind) {
    case "trial-balance":
    case "income-statement":
    case "balance-sheet":
      return <Statement kind={kind} data={data as StatementReport} companyId={companyId} />;
    case "general-ledger":
      return <Ledger data={data as LedgerReport} nextHref={nextHref ?? null} />;
    case "cash-movement":
      return <Cash data={data as CashReport} />;
    case "tax":
      return <Tax data={data as TaxReport} />;
    case "fx":
      return <Fx data={data as FxReport} />;
  }
}

function useName() {
  const locale = useLocale();
  return (r: { name_ar: string; name_en?: string | null }) => (locale === "en" && r.name_en ? r.name_en : r.name_ar);
}

function Empty() {
  const t = useTranslations("accounting.reports");
  return <p className="mz-body">{t("empty")}</p>;
}

function Statement({ kind, data, companyId }: { kind: "trial-balance" | "income-statement" | "balance-sheet"; data: StatementReport; companyId: string }) {
  const t = useTranslations("accounting.reports");
  const totals = data.totals ?? {};
  return (
    <div className="mz-stack mz-stack--lg">
      {kind !== "income-statement" ? <OpeningWarning companyId={companyId} warnings={data.warnings} /> : null}
      {data.branches?.length ? <h2 className="mz-h-feature">{t("consolidated")}</h2> : null}
      <StatementTable kind={kind} rows={data.rows} totals={totals} />
      <TotalsSummary kind={kind} totals={totals} />
      {data.branches?.map((b: BranchBreakdown) => (
        <section key={b.branch_id} className="mz-stack" data-testid="branch-breakdown">
          <h2 className="mz-h-feature">{b.branch_name}</h2>
          <StatementTable kind={kind} rows={b.rows} totals={b.totals} />
          <TotalsSummary kind={kind} totals={b.totals} />
        </section>
      ))}
    </div>
  );
}

function StatementTable({ kind, rows, totals }: { kind: string; rows: StatementRow[]; totals: Record<string, number | boolean> }) {
  const t = useTranslations("accounting.reports");
  const name = useName();
  if (!rows?.length) return <Card><Empty /></Card>;
  const tb = kind === "trial-balance";
  return (
    <Card>
      <div className="mz-table-wrap">
        <table className="mz-table mz-table--dense">
          <thead>
            <tr>
              <th scope="col">{t("columns.code")}</th>
              <th scope="col" className="mz-col-name">{t("columns.account")}</th>
              {tb ? (
                <>
                  <th scope="col" className="mz-num mz-hide-sm">{t("columns.opening")}</th>
                  <th scope="col" className="mz-num">{t("columns.debit")}</th>
                  <th scope="col" className="mz-num">{t("columns.credit")}</th>
                  <th scope="col" className="mz-num">{t("columns.closingDebit")}</th>
                  <th scope="col" className="mz-num">{t("columns.closingCredit")}</th>
                </>
              ) : (
                <th scope="col" className="mz-num">{t("columns.balance")}</th>
              )}
            </tr>
          </thead>
          <tbody>
            {rows.map((r) => (
              <tr key={r.account_id} className={r.is_group ? "is-group" : undefined}>
                <td><span className="mz-code">{r.code}</span></td>
                <td>
                  <span className="mz-tree__name" style={{ paddingInlineStart: `${(r.code.length - 1) * 12}px` }}>
                    <span className={r.is_group ? "mz-tree__group" : undefined}>{name(r)}</span>
                    {r.computed !== undefined ? <span className="mz-meta">({t("computed")})</span> : null}
                  </span>
                </td>
                {tb ? (
                  <>
                    <td className="mz-num mz-hide-sm"><A v={r.opening} /></td>
                    <Num v={r.debit} />
                    <Num v={r.credit} />
                    <Num v={r.closing_debit} />
                    <Num v={r.closing_credit} />
                  </>
                ) : (
                  <Num v={r.balance} />
                )}
              </tr>
            ))}
          </tbody>
          {tb ? (
            <tfoot>
              <tr>
                <td colSpan={2}>{t("totals.total")}</td>
                <td className="mz-hide-sm" />
                <Num v={totals.debit} />
                <Num v={totals.credit} />
                <Num v={totals.closing_debit} />
                <Num v={totals.closing_credit} />
              </tr>
            </tfoot>
          ) : null}
        </table>
      </div>
    </Card>
  );
}

const SUMMARY: Record<string, string[]> = {
  "trial-balance": [],
  "income-statement": ["revenue", "cost_of_sales", "gross_profit", "expense", "net_income"],
  "balance-sheet": ["assets", "liabilities", "equity", "current_year_earnings", "liabilities_and_equity", "difference"],
};

function TotalsSummary({ kind, totals }: { kind: string; totals: Record<string, number | boolean> }) {
  const t = useTranslations("accounting.reports.totals");
  const keys = SUMMARY[kind] ?? [];
  const balanced = totals.balanced;
  return (
    <div className="mz-stack">
      {keys.length ? (
        <Card tone="ice">
          <div className="mz-sum">
            {keys.filter((k) => totals[k] !== undefined).map((k) => (
              <div key={k} className="mz-sum__item">
                <span className="mz-sum__label">{t(k)}</span>
                <A v={totals[k]} />
              </div>
            ))}
          </div>
        </Card>
      ) : null}
      {typeof balanced === "boolean" ? (
        <p className={`mz-diff ${balanced ? "mz-diff--ok" : "mz-diff--bad"}`} role="status">
          {balanced ? t("balanced") : t("unbalanced")}
        </p>
      ) : null}
    </div>
  );
}

function Ledger({ data, nextHref }: { data: LedgerReport; nextHref: string | null }) {
  const t = useTranslations("accounting.reports");
  const name = useName();
  const usd = data.currency && data.currency !== "SDG";
  return (
    <div className="mz-stack">
      <h2 className="mz-h-feature">
        <span className="mz-code">{data.account.code}</span> {name(data.account)}
      </h2>
      <Card>
        <div className="mz-table-wrap">
          <table className="mz-table mz-table--dense">
            <thead>
              <tr>
                <th scope="col">{t("columns.date")}</th>
                <th scope="col">{t("columns.number")}</th>
                <th scope="col" className="mz-col-name">{t("columns.description")}</th>
                {usd ? <th scope="col" className="mz-num">{t("columns.currency")}</th> : null}
                <th scope="col" className="mz-num">{t("columns.debit")}</th>
                <th scope="col" className="mz-num">{t("columns.credit")}</th>
                <th scope="col" className="mz-num">{t("columns.balance")}</th>
              </tr>
            </thead>
            <tbody>
              <tr className="is-group">
                <td colSpan={usd ? 6 : 5}>{t("columns.opening")}</td>
                <Num v={data.opening_balance} />
              </tr>
              {data.rows.map((r) => (
                <tr key={`${r.entry_id}-${r.line_no}`}>
                  <td><bdi dir="ltr">{fmtDate(r.entry_date)}</bdi></td>
                  <td><span className="mz-code">{r.number}</span></td>
                  <td>{r.memo ?? r.description ?? ""}</td>
                  {usd ? <td className="mz-num"><Amount value={fmt(n(r.amount_currency), "accountant", "USD")} currency="USD" /></td> : null}
                  <Num v={r.debit || ""} />
                  <Num v={r.credit || ""} />
                  <Num v={r.balance} />
                </tr>
              ))}
            </tbody>
            <tfoot>
              <tr>
                <td colSpan={usd ? 4 : 3}>{t("totals.total")}</td>
                <Num v={data.totals.debit} />
                <Num v={data.totals.credit} />
                <Num v={data.totals.closing} />
              </tr>
            </tfoot>
          </table>
        </div>
      </Card>
      {nextHref ? (
        <div className="mz-row mz-no-print">
          <Link className="mz-btn" href={nextHref}>{t("nextPage")}</Link>
        </div>
      ) : null}
    </div>
  );
}

function Cash({ data }: { data: CashReport }) {
  const t = useTranslations("accounting.reports");
  if (!data.rows?.length) return <Card><Empty /></Card>;
  return (
    <Card>
      <div className="mz-table-wrap">
        <table className="mz-table mz-table--dense">
          <thead>
            <tr>
              <th scope="col">{t("columns.code")}</th>
              <th scope="col" className="mz-col-name">{t("columns.box")}</th>
              <th scope="col" className="mz-hide-sm">{t("columns.branch")}</th>
              <th scope="col" className="mz-num">{t("columns.opening")}</th>
              <th scope="col" className="mz-num">{t("columns.in")}</th>
              <th scope="col" className="mz-num">{t("columns.out")}</th>
              <th scope="col" className="mz-num">{t("columns.closing")}</th>
            </tr>
          </thead>
          <tbody>
            {data.rows.map((r) => (
              <tr key={r.cash_account_id}>
                <td><span className="mz-code">{r.code}</span></td>
                <td>
                  {r.name}
                  {r.currency_amounts ? (
                    <div className="mz-meta">
                      <Amount value={fmt(n(r.currency_amounts.closing), "accountant", "USD")} currency={r.currency_amounts.currency} />
                    </div>
                  ) : null}
                </td>
                <td className="mz-hide-sm">{r.branch_name}</td>
                <Num v={r.opening} />
                <Num v={r.in} />
                <Num v={r.out} />
                <Num v={r.closing} />
              </tr>
            ))}
          </tbody>
          <tfoot>
            <tr>
              <td colSpan={2}>{t("totals.total")}</td>
              <td className="mz-hide-sm" />
              <Num v={data.totals.opening} />
              <Num v={data.totals.in} />
              <Num v={data.totals.out} />
              <Num v={data.totals.closing} />
            </tr>
          </tfoot>
        </table>
      </div>
    </Card>
  );
}

function SimpleTotals({ items }: { items: [label: string, value: unknown][] }) {
  return (
    <Card tone="ice">
      <div className="mz-sum">
        {items.map(([label, v]) => (
          <div key={label} className="mz-sum__item">
            <span className="mz-sum__label">{label}</span>
            <A v={v} />
          </div>
        ))}
      </div>
    </Card>
  );
}

function AccountTable({ head, rows }: { head: ReactNode; rows: ReactNode }) {
  return (
    <Card>
      <div className="mz-table-wrap">
        <table className="mz-table mz-table--dense">
          <thead>{head}</thead>
          <tbody>{rows}</tbody>
        </table>
      </div>
    </Card>
  );
}

function Tax({ data }: { data: TaxReport }) {
  const t = useTranslations("accounting.reports");
  const name = useName();
  return (
    <div className="mz-stack">
      {data.rows?.length ? (
        <AccountTable
          head={
            <tr>
              <th scope="col">{t("columns.code")}</th>
              <th scope="col" className="mz-col-name">{t("columns.account")}</th>
              <th scope="col">{t("columns.kind")}</th>
              <th scope="col" className="mz-num">{t("columns.debit")}</th>
              <th scope="col" className="mz-num">{t("columns.credit")}</th>
              <th scope="col" className="mz-num">{t("columns.net")}</th>
            </tr>
          }
          rows={data.rows.map((r) => (
            <tr key={r.account_id}>
              <td><span className="mz-code">{r.code}</span></td>
              <td>{name(r)}</td>
              <td>{t(`taxKinds.${r.kind}`)}</td>
              <Num v={r.debit} />
              <Num v={r.credit} />
              <Num v={r.net} />
            </tr>
          ))}
        />
      ) : <Card><Empty /></Card>}
      <SimpleTotals items={[[t("totals.output"), data.totals?.output], [t("totals.input"), data.totals?.input], [t("totals.net_payable"), data.totals?.net_payable]]} />
    </div>
  );
}

function Fx({ data }: { data: FxReport }) {
  const t = useTranslations("accounting.reports");
  const name = useName();
  return (
    <div className="mz-stack">
      {data.rows?.length ? (
        <AccountTable
          head={
            <tr>
              <th scope="col">{t("columns.code")}</th>
              <th scope="col" className="mz-col-name">{t("columns.account")}</th>
              <th scope="col" className="mz-num">{t("columns.debit")}</th>
              <th scope="col" className="mz-num">{t("columns.credit")}</th>
              <th scope="col" className="mz-num">{t("columns.amount")}</th>
            </tr>
          }
          rows={data.rows.map((r) => (
            <tr key={r.account_id}>
              <td><span className="mz-code">{r.code}</span></td>
              <td>{name(r)}</td>
              <Num v={r.debit} />
              <Num v={r.credit} />
              <Num v={r.amount} />
            </tr>
          ))}
        />
      ) : <Card><Empty /></Card>}
      <SimpleTotals items={[[t("totals.fx_gain"), data.totals?.fx_gain], [t("totals.fx_loss"), data.totals?.fx_loss], [t("totals.net"), data.totals?.net]]} />
    </div>
  );
}

/** A report RPC error in plain words (the shared errors.* messages). */
export function ReportError({ text }: { text: string }) {
  return <Banner tone="error">{text}</Banner>;
}
