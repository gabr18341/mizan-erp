import { getTranslations } from "next-intl/server";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { DateFilter } from "@/components/ui/DateFilter";
import { Form } from "@/components/ui/Form";
import { HiddenInput, Select } from "@/components/ui/inputs";
import { FilterBar, Stack } from "@/components/ui/layout";
import { Pagination } from "@/components/ui/Pagination";
import { EmptyState } from "@/components/ui/states";
import { fmtWhen } from "@/features/inventory/components/stock/stock-format";
import type { AuditForm, AuditRow } from "../model";

/** The tables the filter offers (the ones the app's operations audit); any other still shows in the list, by its own name. */
export const AUDIT_TABLES = [
  "sales_invoices", "sales_returns", "sales_quotes", "vouchers", "journal_entries", "accounts", "fiscal_years", "fiscal_periods", "customers",
  "customer_openings", "items", "price_lists", "stock_transfers", "stock_adjustments", "stock_counts", "stock_vouchers", "stock_openings",
  "company_members", "pos_terminals", "pos_shifts", "pos_quick_buttons", "sync_issues", "import_jobs",
] as const;
const ACTIONS = ["insert", "update", "delete", "post", "cancel", "reverse", "approve", "login"] as const;

type Person = { email: string | null; role: string };

/**
 * «سجل التدقيق»: who did what, when, on which record, newest first, 50 a page (audit_log_list). The filters are a GET form; cost-bearing
 * rows are left out by the server for a reader without inventory.cost.view.
 */
export async function AuditLog({ base, keep, rows, form, invalid, nextHref, firstHref, people }: {
  base: string; keep: Record<string, string>; rows: AuditRow[]; form: AuditForm; invalid: (keyof AuditForm)[]; nextHref: string | null; firstHref: string | null;
  people: { byMember: Record<string, Person>; byUser: Record<string, Person> };
}) {
  const [t, roles] = await Promise.all([getTranslations("settings.audit"), getTranslations("roles")]);
  const personText = (p: Person | undefined) => (!p ? null : p.email ?? (roles.has(p.role) ? roles(p.role) : p.role));
  // a person the reader cannot resolve is «عضو», never «النظام» (round 1, minor 7): «النظام» only when the row names nobody
  const who = (r: AuditRow) => personText(r.memberId ? people.byMember[r.memberId] : undefined) ?? personText(r.userId ? people.byUser[r.userId] : undefined)
    ?? (r.memberId || r.userId ? t("someMember") : t("system"));
  const tableText = (x: string | null) => (!x ? "—" : t.has(`tables.${x}`) ? t(`tables.${x}`) : x);
  const actionText = (a: string) => (t.has(`actions.${a}`) ? t(`actions.${a}`) : a.replaceAll("_", " "));
  const members = Object.entries(people.byUser).map(([id, p]) => ({ value: id, label: personText(p) ?? id }));
  return (
    <Stack gap="lg">
      <Card>
        <Form key={JSON.stringify(form)} action={base}>
          {Object.entries(keep).map(([k, v]) => <HiddenInput key={k} name={k} value={v} />)}
          <FilterBar>
            <Select label={t("filter.table")} name="table" defaultValue={form.table}
              options={[{ value: "", label: t("filter.all") }, ...AUDIT_TABLES.map((x) => ({ value: x, label: tableText(x) }))]} />
            <Select label={t("filter.action")} name="action" defaultValue={form.action}
              options={[{ value: "", label: t("filter.all") }, ...ACTIONS.map((a) => ({ value: a, label: actionText(a) }))]} />
            <Select label={t("filter.user")} name="user" defaultValue={form.user} options={[{ value: "", label: t("filter.everyone") }, ...members]} />
            <DateFilter label={t("filter.from")} name="from" defaultValue={invalid.includes("from") ? "" : form.from} error={invalid.includes("from") ? t("filter.badDate") : undefined} />
            <DateFilter label={t("filter.to")} name="to" defaultValue={invalid.includes("to") ? "" : form.to} error={invalid.includes("to") ? t("filter.badDate") : undefined} />
            <Button type="submit">{t("filter.apply")}</Button>
          </FilterBar>
        </Form>
      </Card>
      {invalid.length > 0 ? <Alert tone="warning">{t("filter.ignored")}</Alert> : null}
      {rows.length === 0 ? <EmptyState>{firstHref ? t("emptyPage") : t("empty")}</EmptyState> : (
        <DataTable label={t("title")} rows={rows} rowKey={(r) => String(r.id)} rowAttrs={(r) => ({ "data-testid": `audit-${r.id}` })} columns={[
          { key: "when", header: t("col.when"), cell: (r) => <bdi dir="ltr">{fmtWhen(r.occurredAt)}</bdi> },
          { key: "who", header: t("col.who"), cell: (r) => <bdi dir="ltr">{who(r)}</bdi> },
          { key: "action", header: t("col.action"), kind: "name", cell: (r) => actionText(r.action) },
          { key: "table", header: t("col.table"), cell: (r) => tableText(r.table) },
          { key: "doc", header: t("col.document"), cell: (r) => (r.documentNumber ? <bdi dir="ltr">{r.documentNumber}</bdi> : "—") },
          { key: "changed", header: t("col.changed"), cell: (r) => (r.changed.length ? <bdi dir="ltr">{r.changed.slice(0, 6).join(", ")}{r.changed.length > 6 ? " …" : ""}</bdi> : "—") },
        ]} />
      )}
      <Pagination label={t("pages")} firstHref={firstHref} nextHref={nextHref} firstLabel={t("first")} nextLabel={t("next")} />
    </Stack>
  );
}
