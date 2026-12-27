import { getLocale, getTranslations } from "next-intl/server";
import { Suspense } from "react";
import type { ReactNode } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { Alert, PageState } from "@/components/ui/Alert";
import { DataTable } from "@/components/ui/DataTable";
import { Actions, NoPrint, Stack } from "@/components/ui/layout";
import { PrintAction } from "@/components/ui/PrintAction";
import { PrintReportHeader } from "@/components/ui/PrintDocument";
import { reportScope } from "@/components/print-scope";
import { Tabs } from "@/components/ui/Tabs";
import { PageHeader } from "@/components/ui/text";
import { CsvDownload } from "@/features/purchases/components/CsvDownload";
import { moneyOn } from "@/lib/print/money";
import { qty } from "@/features/sales/components/format";
import { errorMessage } from "@/lib/actions/error-message";
import { filterPeriod } from "@/lib/inventory/reports";
import { hrService } from "@/features/hr/service";
import { RangeFilter } from "@/features/sales/components/RangeFilter";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import type { ShellPermissions } from "@/types/platform";
import { hrShell } from "../hr-ctx";
import { companyLetterhead } from "../../print-letterhead";
import { BranchEmpty, BranchNote } from "@/components/BranchNote";
import { branchScope } from "@/lib/branch/list-scope";

const TABS = ["payroll", "advances", "attendance", "leave"] as const;
type Tab = (typeof TABS)[number];
const GROUPS = ["branch", "month", "employee"] as const;
const allowedTab = (c: ShellPermissions, tab: Tab) =>
  tab === "payroll" ? !!c.hrPayrollView : tab === "advances" ? !!(c.hrView || c.hrAdvances || c.hrPayrollView)
    // the branch manager (attendance alone) gets the attendance tab only, reached from «حضور اليوم» (carry 3; fix round 1)
    : tab === "attendance" ? !!(c.hrView || c.hrAttendance) : !!c.hrView;

type Row = Record<string, unknown>;
type Col = { key: string; num?: boolean; money?: boolean; value: (r: Row) => string | number };

export default function HrReportsPage({ params, searchParams }: PageProps<"/[companyId]/hr/reports">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="report" />}>
      <Reports params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/**
 * The four HR reports (PRD 07 §8, R3): the payroll summary (hr.payroll.view: by branch, month or employee; approved and paid runs only),
 * the advances (today's balance), attendance over a period (no pay) and leave balances of a year. Each tab is offered to who may read it;
 * each exports to CSV and prints (A4 landscape or the phone).
 */
async function Reports({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await hrShell(companyId, (c) => TABS.some((x) => allowedTab(c, x)), "reports");
  if (refusal || !shell) return refusal;
  const [t, tPrint] = await Promise.all([getTranslations("hr.reports"), getTranslations("printDoc")]);
  const money = moneyOn((await getLocale()) === "en"); // the page's table is the printed one
  const tabs = TABS.filter((x) => allowedTab(shell.can, x));
  const tab = tabs.find((x) => x === sp.tab) ?? tabs[0];
  const group = GROUPS.find((g) => g === sp.group) ?? "branch";
  const branch = currentBranchId(sp, shell.branches);
  const period = filterPeriod(sp);
  const held = (tab === "payroll" || tab === "attendance") && period.blocked; // the other tabs have no period
  const range = { from: period.from, to: period.to };
  const year = typeof sp.year === "string" && /^\d{4}$/.test(sp.year) ? Number(sp.year) : undefined;
  const branchIds = branch ? [branch] : undefined;
  const name = tab === "payroll" ? "payroll_summary" : tab === "leave" ? "leave_balances" : tab;
  const [res, letterhead] = await Promise.all([held ? { data: null, code: null, detail: undefined } : hrService.report(companyId, name, {
    branch_ids: branchIds,
    ...(tab === "payroll" ? { from: range.from, to: range.to, group_by: group } : {}),
    ...(tab === "attendance" ? { from: range.from, to: range.to } : {}),
    ...(tab === "leave" ? { year } : {}),
  }), companyLetterhead(companyId)]);
  const branchName = new Map(shell.branches.map((b) => [b.id, b.nameAr]));
  const s = (r: Row, k: string) => (r[k] === null || r[k] === undefined ? "" : String(r[k]));
  const n = (r: Row, k: string) => Number(r[k] ?? 0);

  let cols: Col[] = [];
  let rows: Row[] = res.data?.rows ?? [];
  if (tab === "payroll") {
    const key: Col = group === "branch" ? { key: "branch", value: (r) => s(r, "branch_name_ar") }
      : group === "month" ? { key: "month", value: (r) => s(r, "month") } : { key: "employee", value: (r) => `${s(r, "full_name")} (${s(r, "code")})` };
    // M4: by employee, the social insurance number - the server sends the key only to hr.employees.manage of the employee's branch
    const si: Col[] = group === "employee" && rows.some((r) => "social_insurance_no" in r) ? [{ key: "social_insurance_no", value: (r) => s(r, "social_insurance_no") }] : [];
    cols = [key, ...si, { key: "employees", num: true, value: (r) => n(r, "employees") },
      ...["basic", "absence", "late", "overtime", "allowances", "deductions", "adjustments", "advances", "net", "paid", "outstanding", "employer_contributions"]
        .map((k) => ({ key: k, num: true, money: true, value: (r: Row) => n(r, k) }))];
  } else if (tab === "advances") {
    cols = [{ key: "number", value: (r) => s(r, "number") }, { key: "employee", value: (r) => s(r, "employee_name") }, { key: "date", value: (r) => s(r, "advance_date") },
      { key: "status", value: (r) => t(`advStatus.${s(r, "status") || "active"}`) },
      ...["amount", "deducted", "remaining"].map((k) => ({ key: k, num: true, money: true, value: (r: Row) => n(r, k) }))];
  } else if (tab === "attendance") {
    cols = [{ key: "employee", value: (r) => `${s(r, "full_name")} (${s(r, "code")})` }, { key: "branch", value: (r) => branchName.get(s(r, "branch_id")) ?? "" },
      ...["days", "present_days", "absent_days", "leave_days", "late_days", "late_minutes", "overtime_hours"].map((k) => ({ key: k, num: true, value: (r: Row) => n(r, k) }))];
  } else {
    // one row per (employee, leave type)
    rows = rows.flatMap((r) => ((r.balances as Row[] | undefined) ?? []).map((b) => ({ ...b, full_name: r.full_name, code: r.code, employee_id: r.employee_id })));
    cols = [{ key: "employee", value: (r) => `${s(r, "full_name")} (${s(r, "code")})` }, { key: "type", value: (r) => s(r, "name_ar") },
      ...["entitled", "used", "available"].map((k) => ({ key: k, num: true, value: (r: Row) => (r[k] === null || r[k] === undefined ? "—" : n(r, k)) }))];
  }
  const show = (c: Col, r: Row): ReactNode => {
    const v = c.value(r);
    return c.num ? <bdi dir="ltr">{typeof v === "number" ? (c.money ? money(v) : qty(v)) : v}</bdi> : <bdi>{v}</bdi>;
  };
  // unified printing: what the printed report covers, under the letterhead; the days are the answer's own (none on the advances: today's balance)
  const answer = res.data as { from?: string; to?: string; year?: number } | undefined;
  const printed = await reportScope({ shell, branchIds, from: answer?.from ?? range.from, to: answer?.to ?? range.to,
    extra: [
      ...(tab === "leave" && (answer?.year ?? year) ? [{ term: tPrint("year"), value: <bdi dir="ltr">{answer?.year ?? year}</bdi> }] : []),
      ...(tab === "payroll" ? [{ term: t("groupLabel"), value: t(`group.${group}`) }] : []),
    ], part: !!res.data?.truncated });
  const base = `/${companyId}/hr/reports`;
  const keep = { tab, ...(tab === "payroll" ? { group } : {}), ...(branch ? { branch } : {}) };
  const query = (extra: Record<string, string>) => `${base}?${new URLSearchParams({ ...keep, ...period.params, ...extra })}`;
  const scope = branchScope(shell, sp, base);
  const terr = await getTranslations("errors");
  let body: ReactNode;
  if (held && !period.inverted) body = null; // a refused date is said at its field
  else if (!res.data) body = <PageState tone="error">{held ? terr("form.from.after_to") : res.code === "INSUFFICIENT_PERMISSION" ? t("who")
    : res.code === "VALIDATION_FAILED" ? errorMessage(terr, { ok: false, code: res.code, detail: res.detail }) : t("failed")}</PageState>;
  else if (rows.length === 0) body = <BranchEmpty scope={scope}>{t("empty")}</BranchEmpty>;
  else {
    body = (
      <Stack>
        <NoPrint><CsvDownload fileName={`${t(`file.${tab}`)}.csv`} header={cols.map((c) => t(`col.${c.key}`))} rows={rows.map((r) => cols.map((c) => c.value(r)))} /></NoPrint>
        {res.data.truncated ? <Alert tone="info">{t("truncated")}</Alert> : null}
        <DataTable label={t(`tab.${tab}`)} rows={rows} rowKey={(r) => `${s(r, "id")}${s(r, "employee_id")}${s(r, "leave_type_id")}${s(r, "branch_id")}${s(r, "month")}`}
          columns={cols.map((c, i) => ({ key: c.key, header: t(`col.${c.key}`), kind: c.num ? ("num" as const) : i === 0 ? ("name" as const) : undefined, cell: (r: Row) => show(c, r) }))}
          footer={tab === "payroll" && res.data.totals ? Object.fromEntries([[cols[0].key, t("total")], ...cols.slice(1).map((c) => [c.key, show(c, res.data!.totals as Row)])]) : undefined} />
      </Stack>
    );
  }
  return (
    <Stack gap="lg">
      <PageHeader noPrint title={t("title")} intro={t("intro")} actions={held ? undefined : <Actions><PrintAction label={t("print")} /></Actions>} />
      <NoPrint><BranchNote scope={scope} /></NoPrint>
      <Tabs label={t("tabsLabel")} active={tab} items={tabs.map((x) => ({ id: x, label: t(`tab.${x}`), href: hrefWithBranch(`${base}?tab=${x}`, branch) }))} />
      <NoPrint>
        {tab === "payroll" || tab === "attendance" ? <RangeFilter action={base} period={period} keep={keep}
          labels={{ from: t("from"), to: t("to"), apply: t("apply") }} /> : null}
        {tab === "payroll" ? <Tabs label={t("groupLabel")} active={group} items={GROUPS.map((g) => ({ id: g, label: t(`group.${g}`), href: query({ group: g }) }))} /> : null}
      </NoPrint>
      {body}
      {held ? null : <PrintReportHeader {...letterhead} title={`${t("title")} — ${t(`tab.${tab}`)}`} scope={printed} />}
    </Stack>
  );
}
