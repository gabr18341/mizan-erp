import Decimal from "decimal.js";
import { useLocale, useTranslations } from "next-intl";
import Link from "next/link";
import type { ReactNode } from "react";
import { Amount } from "@/components/ui/Amount";
import { Banner } from "@/components/ui/Banner";
import { Card } from "@/components/ui/Card";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Text } from "@/components/ui/text";
import { PageState } from "@/components/ui/Alert";
import type {
  BranchBreakdown,
  CashReport,
  FxReport,
  InterbranchReport,
  LedgerReport,
  ReportKind,
  StatementReport,
  StatementRow,
  TaxKind,
  TaxReport,
} from "@/types/accounting";
import { fmt, fmtDate } from "./format";
import { ReportWarnings } from "./OpeningWarning";
import { treeRows } from "./statement-tree";
import { supplyLines, TAX_KINDS } from "./tax-kind-model";
import type { SupplyLine } from "./tax-kind-model";

const n = (v: unknown) => (v === undefined || v === null ? "0" : String(v));
/** A ledger figure without the currency code (the report is in SDG, said once in the title row); zero reads "—". */
const A = ({ v }: { v: unknown }) => {
  const s = n(v);
  if (s === "" || Number(s) === 0) return <span className="mz-meta" aria-label="0">—</span>;
  return <bdi className="mz-amount" dir="ltr">{fmt(s)}</bdi>;
};
const Num = ({ v }: { v: unknown }) => <td className="mz-num"><A v={v} /></td>;

/** One accounting report (Task 7 result shapes) as a ledger table, with totals, warnings and the per-branch breakdown. */
type BranchName = { id: string; name: string };

export function ReportView({ kind, data, companyId, nextHref, branches = [], wholeCompany = false }: {
  kind: ReportKind;
  data: unknown;
  companyId: string;
  /** General ledger: link to the next page, when there is one. */
  nextHref?: string | null;
  /** Names of the caller's branches (general ledger counterparty, reconciliation pairs). */
  branches?: BranchName[];
  /** Every branch of the company is in scope (labels the reconciliation total as the company balance). */
  wholeCompany?: boolean;
}) {
  // Cash, tax, fx, inter-branch and ledger results say when lines of cost-restricted entries were left out for this caller.
  const omitted = (data as { restricted_lines_omitted?: boolean } | null)?.restricted_lines_omitted === true;
  return (
    <>
      {omitted ? <RestrictedNote /> : null}
      <ReportBody kind={kind} data={data} companyId={companyId} nextHref={nextHref} branches={branches} wholeCompany={wholeCompany} />
    </>
  );
}

function RestrictedNote() {
  const t = useTranslations("accounting.reports");
  return <Banner tone="warn">{t("restrictedOmitted")}</Banner>;
}

function ReportBody({ kind, data, companyId, nextHref, branches = [], wholeCompany = false }: {
  kind: ReportKind;
  data: unknown;
  companyId: string;
  nextHref?: string | null;
  branches?: BranchName[];
  wholeCompany?: boolean;
}) {
  switch (kind) {
    case "trial-balance":
    case "income-statement":
    case "balance-sheet":
      return <Statement kind={kind} data={data as StatementReport} companyId={companyId} />;
    case "general-ledger":
      return <Ledger data={data as LedgerReport} nextHref={nextHref ?? null} branches={branches} />;
    case "cash-movement":
      return <Cash data={data as CashReport} />;
    case "tax":
      return <Tax data={data as TaxReport} />;
    case "fx":
      return <Fx data={data as FxReport} />;
    case "interbranch":
      return <Interbranch data={data as InterbranchReport} companyId={companyId} branches={branches} wholeCompany={wholeCompany} />;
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
      {kind !== "income-statement" ? <ReportWarnings companyId={companyId} warnings={data.warnings} /> : null}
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
            {treeRows(rows).map(({ row: r, depth }) => (
              <tr key={`${r.account_id}${r.reclassified ? "-r" : ""}`} className={r.is_group ? "is-group" : undefined}
                data-testid={r.reclassified ? "reclassified-row" : undefined}>
                <td><span className="mz-code">{r.code}</span></td>
                <td>
                  <span className="mz-tree__name" style={{ paddingInlineStart: `${depth * 12}px` }}>
                    <span className={r.is_group ? "mz-tree__group" : undefined}>{name(r)}</span>
                    {r.computed !== undefined ? <span className="mz-meta">({t("computed")})</span> : null}
                    {r.reclassified ? <span className="mz-tag" title={t("reclassifiedHint")}>{t("reclassified")}</span> : null}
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
            <tfoot className="mz-table__foot">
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

function Ledger({ data, nextHref, branches }: { data: LedgerReport; nextHref: string | null; branches: BranchName[] }) {
  const t = useTranslations("accounting.reports");
  const name = useName();
  const usd = data.currency && data.currency !== "SDG";
  // Inter-branch (1155) lines carry the other branch; the column appears only when some line has one.
  const cp = data.rows.some((r) => r.counterparty_branch_id);
  const branchName = (id: string | null | undefined) => (id ? branches.find((b) => b.id === id)?.name ?? "—" : "");
  const extra = (usd ? 1 : 0) + (cp ? 1 : 0);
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
                {cp ? <th scope="col">{t("columns.counterparty")}</th> : null}
                {usd ? <th scope="col" className="mz-num">{t("columns.currency")}</th> : null}
                <th scope="col" className="mz-num">{t("columns.debit")}</th>
                <th scope="col" className="mz-num">{t("columns.credit")}</th>
                <th scope="col" className="mz-num">{t("columns.balance")}</th>
              </tr>
            </thead>
            <tbody>
              <tr className="is-group">
                <td colSpan={5 + extra}>{t("columns.opening")}</td>
                <Num v={data.opening_balance} />
              </tr>
              {data.rows.map((r) => (
                <tr key={`${r.entry_id ?? `agg-${r.entry_date}`}-${r.line_no}`} data-aggregated={r.aggregated ? "true" : undefined}>
                  <td><bdi dir="ltr">{fmtDate(r.entry_date)}</bdi></td>
                  <td><span className="mz-code">{r.number ?? ""}</span></td>
                  <td>{r.aggregated ? t("payrollAggregated") : r.memo ?? r.description ?? ""}</td>
                  {cp ? <td data-testid="ledger-counterparty">{branchName(r.counterparty_branch_id)}</td> : null}
                  {usd ? <td className="mz-num"><Amount value={fmt(n(r.amount_currency), "accountant", "USD")} currency="USD" /></td> : null}
                  <Num v={r.debit || ""} />
                  <Num v={r.credit || ""} />
                  <Num v={r.balance} />
                </tr>
              ))}
            </tbody>
            <tfoot className="mz-table__foot">
              <tr>
                <td colSpan={3 + extra}>{t("totals.total")}</td>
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
          <tfoot className="mz-table__foot">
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
      <TaxSupplies supplies={data.supplies} />
    </div>
  );
}

/**
 * T006 M1: the taxable value of the window by tax kind (standard / zero-rated / exempt), sales beside purchases. A VAT return reports
 * zero-rated and exempt supplies apart; both carry no tax, so the account rows above cannot show them. Purchases are null for a member
 * without the cost view (their net is a cost): the column reads «—» and a line says why.
 */
function TaxSupplies({ supplies }: { supplies: TaxReport["supplies"] }) {
  const t = useTranslations("accounting.reports.supplies");
  const lines = supplyLines(supplies);
  if (!lines.length) return null;
  const amount = (side: SupplyLine["side"], kind: TaxKind) => lines.find((l) => l.side === side && l.kind === kind)?.amount ?? null;
  const hidden = supplies?.purchases == null;
  return (
    <section className="mz-stack" data-testid="tax-supplies">
      <h2 className="mz-h-feature">{t("title")}</h2>
      <Text variant="meta">{t("hint")}</Text>
      <AccountTable
        head={
          <tr>
            <th scope="col" className="mz-col-name">{t("kind")}</th>
            <th scope="col" className="mz-num">{t("sales")}</th>
            <th scope="col" className="mz-num">{t("purchases")}</th>
          </tr>
        }
        rows={TAX_KINDS.map((k) => (
          <tr key={k}>
            <th scope="row">{t(`kinds.${k}`)}</th>
            <Num v={amount("sales", k)} />
            {hidden ? (
              // the dash is decoration; a screen reader hears that the figure is not shown (the line under the table says why)
              <td className="mz-num"><span className="mz-meta" aria-hidden="true">—</span><span className="mz-sr">{t("hiddenCell")}</span></td>
            ) : <Num v={amount("purchases", k)} />}
          </tr>
        ))}
      />
      {hidden ? <Text variant="meta">{t("purchasesHidden")}</Text> : null}
    </section>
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

function Interbranch({ data, companyId, branches, wholeCompany }: {
  data: InterbranchReport; companyId: string; branches: BranchName[]; wholeCompany: boolean;
}) {
  const t = useTranslations("accounting.reports");
  const known = new Map<string, string>(branches.map((b) => [b.id, b.name]));
  for (const r of data.rows ?? []) {
    known.set(r.branch_id, r.branch_name);
    known.set(r.counterparty_branch_id, r.counterparty_name);
  }
  const bn = (id: string) => known.get(id) ?? "—";
  const total = data.totals?.company_balance ?? 0;
  return (
    <div className="mz-stack mz-stack--lg">
      <ReportWarnings companyId={companyId} warnings={data.warnings} only={["INTERBRANCH_NOT_ZERO"]} />
      <p className="mz-body">{t("interbranch.intro")}</p>
      <section className="mz-stack">
        <h2 className="mz-h-feature">{t("interbranch.rows")}</h2>
        {data.rows?.length ? (
          <AccountTable
            head={
              <tr>
                <th scope="col" className="mz-col-name">{t("columns.branch")}</th>
                <th scope="col" className="mz-col-name">{t("columns.counterparty")}</th>
                <th scope="col" className="mz-num">{t("columns.owedBy")}</th>
                <th scope="col" className="mz-num">{t("columns.owedTo")}</th>
              </tr>
            }
            rows={data.rows.map((r) => (
              <tr key={`${r.branch_id}-${r.counterparty_branch_id}`}>
                <td>{r.branch_name}</td>
                <td>{r.counterparty_name}</td>
                <Num v={r.side === "debit" ? r.balance : 0} />
                <Num v={r.side === "credit" ? String(r.balance).replace("-", "") : 0} />
              </tr>
            ))}
          />
        ) : <Card><Empty /></Card>}
      </section>
      <section className="mz-stack">
        <h2 className="mz-h-feature">{t("interbranch.pairs")}</h2>
        {data.pairs?.length ? <p className="mz-meta" data-testid="interbranch-pairs-legend">{t("interbranch.pairsLegend")}</p> : null}
        {data.pairs?.length ? (
          <AccountTable
            head={
              <tr>
                <th scope="col">{t("columns.branchA")}</th>
                <th scope="col">{t("columns.branchB")}</th>
                <th scope="col" className="mz-num">{t("columns.aTowardB")}</th>
                <th scope="col" className="mz-num">{t("columns.bTowardA")}</th>
                <th scope="col">{t("columns.matched")}</th>
              </tr>
            }
            rows={data.pairs.map((p) => {
              // matched: A's balance toward B is exactly the opposite of B's toward A (the RPC decides).
              const diff = new Decimal(String(p.a_toward_b)).plus(String(p.b_toward_a)).abs().toFixed(2);
              return (
                <tr key={`${p.branch_a}-${p.branch_b}`} className={p.matched ? undefined : "is-mismatch"} data-testid="interbranch-pair">
                  <td>{bn(p.branch_a)}</td>
                  <td>{bn(p.branch_b)}</td>
                  <td className="mz-num"><SignedAmount v={p.a_toward_b} dashZero /></td>
                  <td className="mz-num"><SignedAmount v={p.b_toward_a} dashZero /></td>
                  <td>
                    <StatusBadge tone={p.matched ? "posted" : "cancelled"}>
                      {p.matched ? t("interbranch.matched") : t("interbranch.mismatch", { amount: fmt(diff) })}
                    </StatusBadge>
                  </td>
                </tr>
              );
            })}
          />
        ) : <Card><p className="mz-body">{t("interbranch.noPairs")}</p></Card>}
      </section>
      <Card tone="ice">
        <div className="mz-sum">
          <div className="mz-sum__item" data-testid="interbranch-total">
            <span className="mz-sum__label">{wholeCompany ? t("interbranch.companyTotal") : t("interbranch.visibleTotal")}</span>
            {/* Only the company balance must be zero; a partial scope can legitimately be anything. */}
            <span className={wholeCompany ? (Number(total) === 0 ? "mz-diff--ok" : "mz-diff--bad") : undefined}>
              <SignedAmount v={total} />
            </span>
          </div>
        </div>
      </Card>
    </div>
  );
}

/** A signed figure (debit positive) with its sign kept: «له» positive, «عليه» negative. dashZero: zero reads "—" (table cells). */
function SignedAmount({ v, dashZero = false }: { v: unknown; dashZero?: boolean }) {
  const s = n(v);
  if (dashZero && (s === "" || Number(s) === 0)) return <span className="mz-meta" aria-label="0">—</span>;
  return <bdi className="mz-amount" dir="ltr">{Number(s) === 0 ? "0.00" : fmt(s)}</bdi>;
}

/** A report RPC error in plain words (the shared errors.* messages). */
export function ReportError({ text }: { text: string }) {
  return <PageState tone="error">{text}</PageState>;
}
