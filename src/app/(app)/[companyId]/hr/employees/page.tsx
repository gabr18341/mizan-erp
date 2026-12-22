import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { WithReturn } from "@/components/ReturnBanner";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { Form } from "@/components/ui/Form";
import { Select, TextInput } from "@/components/ui/inputs";
import { Actions, FilterBar, Stack } from "@/components/ui/layout";
import { Link } from "@/components/ui/Link";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { EmptyState } from "@/components/ui/states";
import { PageHeader } from "@/components/ui/text";
import { day } from "@/features/sales/components/format";
import { hrService } from "@/features/hr/service";
import { hrShell } from "../hr-ctx";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";

export default function EmployeesPage({ params, searchParams }: PageProps<"/[companyId]/hr/employees">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Employees params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/**
 * «الموظفون» (PRD 06 §2): search by name, code or phone; active or whose service ended; branch and department. No pay here (q9: the
 * salary is on the employee's card for hr.payroll.view only). Add one or import a file (hr.employees.manage).
 */
async function Employees({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await hrShell(companyId, (c) => !!(c.hrView || c.hrEmployees), "employees");
  if (refusal || !shell) return refusal;
  const t = await getTranslations("hr.employees");
  const q = typeof sp.q === "string" ? sp.q.slice(0, 100) : "";
  const status = sp.status === "ended" || sp.status === "all" ? sp.status : "active";
  const departments = await hrService.departments(companyId);
  // branch and department filters (fix round 1): only values the member can see are honoured
  const branchId = typeof sp.branch === "string" && shell.branches.some((b) => b.id === sp.branch) ? sp.branch : "";
  const departmentId = typeof sp.department === "string" && departments.some((d) => d.id === sp.department) ? sp.department : "";
  const rows = await hrService.employees(companyId, { q, status, branchId: branchId || undefined, departmentId: departmentId || undefined });
  const dept = new Map(departments.map((d) => [d.id, d.nameAr]));
  const branch = new Map(shell.branches.map((b) => [b.id, b.nameAr]));
  const base = `/${companyId}/hr/employees`;
  const addHref = hrefWithBranch(`${base}/new`, currentBranchId(sp, shell.branches));
  const canManage = !!shell.can.hrEmployees;
  return (
    <WithReturn companyId={companyId} sp={sp}>
      <Stack gap="lg">
        <PageHeader title={t("title")} intro={t("intro")} actions={canManage ? (
          <Actions>
            <Button variant="primary" icon="plus" href={addHref} data-testid="employee-add">{t("add")}</Button>
            <Button icon="upload" href={hrefWithBranch(`${base}/import`, currentBranchId(sp, shell.branches))}>{t("import")}</Button>
          </Actions>
        ) : undefined} />
        <Card>
          <Form key={`${q}|${status}|${branchId}|${departmentId}`} action={base}>
            <FilterBar>
              <TextInput label={t("search")} name="q" type="search" defaultValue={q} autoComplete="off" dir="auto" maxLength={100} />
              <Select label={t("status")} name="status" defaultValue={status}
                options={[{ value: "active", label: t("statusActive") }, { value: "ended", label: t("statusEnded") }, { value: "all", label: t("statusAll") }]} />
              {shell.branches.length > 1 ? <Select label={t("branch")} name="branch" defaultValue={branchId}
                options={[{ value: "", label: t("allBranches") }, ...shell.branches.map((b) => ({ value: b.id, label: b.nameAr }))]} /> : null}
              {departments.length > 0 ? <Select label={t("department")} name="department" defaultValue={departmentId}
                options={[{ value: "", label: t("allDepartments") }, ...departments.map((d) => ({ value: d.id, label: d.nameAr }))]} /> : null}
              <Button type="submit">{t("apply")}</Button>
            </FilterBar>
          </Form>
        </Card>
        {rows.length === 0 ? (
          <EmptyState action={canManage ? <Button variant="primary" href={addHref}>{t("add")}</Button> : undefined}>{q || branchId || departmentId ? t("noMatch") : t("empty")}</EmptyState>
        ) : (
          <DataTable label={t("title")} rows={rows} rowKey={(r) => r.id} rowAttrs={(r) => ({ "data-testid": `employee-${r.code}` })}
            rowState={(r) => (r.status === "active" ? undefined : "inactive")} columns={[
              { key: "name", header: t("name"), kind: "name", rowHeader: true, cell: (r) => <Link href={hrefWithBranch(`${base}/${r.id}`, currentBranchId(sp, shell.branches))}><bdi>{r.fullName}</bdi></Link> },
              { key: "code", header: t("code"), cell: (r) => <bdi dir="ltr">{r.code}</bdi> },
              { key: "branch", header: t("branch"), cell: (r) => <bdi>{branch.get(r.branchId) ?? "—"}</bdi> },
              { key: "dept", header: t("department"), cell: (r) => (r.departmentId ? <bdi>{dept.get(r.departmentId) ?? "—"}</bdi> : "—") },
              { key: "job", header: t("job"), cell: (r) => (r.jobTitle ? <bdi>{r.jobTitle}</bdi> : "—") },
              { key: "phone", header: t("phone"), cell: (r) => (r.phone ? <bdi dir="ltr">{r.phone}</bdi> : "—") },
              { key: "hired", header: t("hiredOn"), cell: (r) => <bdi dir="ltr">{day(r.hiredOn)}</bdi> },
              { key: "state", header: t("state"), cell: (r) => <StatusBadge tone={r.status === "active" ? "posted" : "neutral"}>{r.status === "active" ? t("active") : t("ended")}</StatusBadge> },
            ]} />
        )}
      </Stack>
    </WithReturn>
  );
}
