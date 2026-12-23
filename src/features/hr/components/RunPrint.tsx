import { getTranslations } from "next-intl/server";
import { PrintDocument, PrintTable } from "@/components/ui/PrintDocument";
import type { PrintColumn } from "@/components/ui/PrintDocument";
import type { Letterhead } from "@/components/print-letterhead";
import { money } from "@/features/sales/components/format";
import type { PayrollLine, RunDetail } from "@/types/hr";
import { dayTime } from "@/lib/date/dates";
import { sumMoney } from "../hr-model";

/**
 * A payroll run on paper (unified printing, A4 landscape): the month, number and status beside the letterhead, one row per employee with
 * the columns the run's screen shows (RunView), the totals in the closing row, and the signatures of who prepared, checked and approved it.
 * Paper only: the page prints it alone (PrintAction scope "document").
 */
export async function RunPrint({ run, branchNames, letterhead }: { run: RunDetail; branchNames: Record<string, string>; letterhead: Letterhead }) {
  const [t, tr, tp] = await Promise.all([getTranslations("hr.payroll"), getTranslations("hr.run"), getTranslations("printDoc")]);
  const correction = run.kind === "correction";
  const done = run.status === "approved" || run.status === "paid";
  const total = (pick: (l: PayrollLine) => (number | string)[]) => <bdi dir="ltr">{money(sumMoney(run.lines.flatMap(pick)))}</bdi>;
  const figure = (v: number | string) => <bdi dir="ltr">{money(v)}</bdi>;
  const columns: PrintColumn<PayrollLine>[] = [
    { key: "name", header: tr("employee"), cell: (l) => <><bdi>{l.fullName}</bdi> <bdi dir="ltr">({l.employeeCode})</bdi></> },
    { key: "branch", header: tr("branch"), hidden: run.branchId !== null, cell: (l) => <bdi>{branchNames[l.branchId] ?? "—"}</bdi> },
    { key: "days", header: tr("days"), num: true, hidden: correction, cell: (l) => <bdi dir="ltr">{l.daysServed}</bdi> },
    { key: "basic", header: tr("basic"), num: true, hidden: correction, cell: (l) => figure(l.basic) },
    { key: "plus", header: tr("plus"), num: true, hidden: correction, cell: (l) => figure(sumMoney([l.overtime, l.allowances])) },
    { key: "minus", header: tr("minus"), num: true, hidden: correction, cell: (l) => figure(sumMoney([l.absence, l.late, l.deductions])) },
    { key: "adj", header: tr("adjustments"), num: true, cell: (l) => figure(l.adjustments) },
    { key: "adv", header: tr("advances"), num: true, hidden: correction, cell: (l) => figure(l.advances) },
    { key: "net", header: tr("net"), num: true, cell: (l) => figure(l.net) },
    { key: "paid", header: tr("paidCol"), num: true, hidden: !done, cell: (l) => figure(l.paidAmount) },
  ];
  return (
    <PrintDocument
      {...letterhead}
      title={tp("kind.payrollRun")}
      number={run.number}
      meta={[
        { term: t("month"), value: <bdi dir="ltr">{run.month.slice(0, 7)}</bdi> },
        { term: t("branch"), value: run.branchId ? <bdi>{branchNames[run.branchId] ?? "—"}</bdi> : t("allBranches") },
        { term: t("kind"), value: t(`kindName.${run.kind}`) },
        { term: tp("currency"), value: <bdi dir="ltr">SDG</bdi> },
        ...(run.exchangeRate ? [{ term: tp("rate"), value: <bdi dir="ltr">{String(run.exchangeRate)}</bdi> }] : []),
        ...(run.correctsRunNumber ? [{ term: t("corrects"), value: <bdi dir="ltr">{run.correctsRunNumber}</bdi> }] : []),
      ]}
      status={{ label: t(`status.${run.status}`), tone: run.status === "draft" ? "draft" : run.status === "cancelled" ? "void" : "ok" }}
      notice={run.status === "cancelled" ? <>{t("status.cancelled")}{run.cancelReason ? <> — {t("cancelReason")}: <bdi>{run.cancelReason}</bdi></> : null}</> : null}
      notes={run.reason ? [{ label: t("reason"), value: <bdi>{run.reason}</bdi> }] : []}
      trail={run.approvedAt ? [{ key: "approved", label: t("status.approved"), when: dayTime(new Date(run.approvedAt)) }] : []}
      signatures={[tp("sign.preparedBy"), tp("sign.accountant"), tp("sign.approvedBy")]}
      footer={letterhead.footer}
    >
      {(close) => (
        <PrintTable close={close} label={tr("lines")} rows={run.lines} rowKey={(l) => l.id} numbered columns={columns} foot={{
          name: tr("total"),
          basic: total((l) => [l.basic]),
          plus: total((l) => [l.overtime, l.allowances]),
          minus: total((l) => [l.absence, l.late, l.deductions]),
          adj: total((l) => [l.adjustments]),
          adv: total((l) => [l.advances]),
          net: total((l) => [l.net]),
          paid: total((l) => [l.paidAmount]),
        }} />
      )}
    </PrintDocument>
  );
}
