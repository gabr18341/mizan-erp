import { getTranslations } from "next-intl/server";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DateFilter } from "@/components/ui/DateFilter";
import { Form } from "@/components/ui/Form";
import { HiddenInput, Select, TextInput } from "@/components/ui/inputs";
import { FilterBar, Stack } from "@/components/ui/layout";
import { Pagination } from "@/components/ui/Pagination";
import { EmptyState } from "@/components/ui/states";
import { fmtWhen } from "@/features/inventory/components/stock/stock-format";
import type { AuditForm } from "../model";
import { auditLine } from "../operations";
import type { AuditNames, Operation, Part, Words } from "../operations";
import { OperationList } from "@/components/ui/OperationList";
import type { OperationRow } from "@/components/ui/OperationList";

/** What the filter offers, each with the right that shows it: a kind the reader never gets is not in the list. */
const TYPES: [string, "cost" | "payroll" | "advances" | null][] = [
  ["sales_invoices", null], ["sales_returns", null], ["sales_quotes", null], ["delivery_notes", null], ["customers", null],
  ["purchase_invoices", "cost"], ["receipt_notes", "cost"], ["purchase_orders", "cost"], ["purchase_returns", "cost"], ["purchase_claims", "cost"], ["purchase_expenses", "cost"], ["suppliers", null], ["vouchers", null], ["journal_entries", null], ["accounts", null],
  ["cash_accounts", null], ["exchange_rates", null], ["fiscal_periods", null], ["items", null], ["price_lists", null], ["stock_transfers", null], ["stock_counts", null],
  ["stock_adjustments", null], ["stock_vouchers", null], ["pos_shifts", null], ["pos_terminals", null], ["sync_issues", null], ["employees", null], ["employee_advances", "advances"],
  ["payroll_runs", "payroll"], ["company_members", null], ["company_role_overrides", null], ["import_jobs", null],
];
export const auditTypes = (can: { costView?: boolean; hrPayrollView?: boolean; hrAdvances?: boolean }): string[] =>
  TYPES.filter(([, need]) => need === null || (need === "cost" ? can.costView : need === "payroll" ? can.hrPayrollView : can.hrPayrollView || can.hrAdvances)).map(([x]) => x);

type Person = { email: string | null; role: string };

/**
 * «سجل التدقيق»: one line for each operation, the latest first, 50 a page: what was done, on which document, what changed and by whom. The filters are a GET
 * form. What the reader may not see the server left out (audit_log_list); a record he cannot read is said without its name, figures or link (operations.ts).
 */
export async function AuditLog({ base, keep, operations, names, types, hrefOf, form, invalid, inverted = false, nextHref, firstHref, people }: {
  base: string; keep: Record<string, string>; operations: Operation[]; names: AuditNames; types: string[]; hrefOf: (path: string) => string;
  form: AuditForm; invalid: (keyof AuditForm)[]; /** the start is after the end: nothing was read */ inverted?: boolean; nextHref: string | null; firstHref: string | null;
  people: { byMember: Record<string, Person>; byUser: Record<string, Person> };
}) {
  const [t, w, roles, perms, errors] = await Promise.all([getTranslations("settings.audit"), getTranslations("auditLog"), getTranslations("roles"), getTranslations("settings.inventory.mine.keys"), getTranslations("errors")]);
  const words = w as unknown as Words, roleWords = roles as unknown as Words, permWords = perms as unknown as Words;
  const permission = (code: string) => { const k = code.replaceAll(".", "_"); return permWords.has(k) ? permWords(k) : null; };
  const roleOf = (p: Person) => (roleWords.has(p.role) ? roleWords(p.role) : "");
  const find = (id: string | null) => (id ? people.byMember[id] ?? people.byUser[id] : undefined);
  const personText = (id: string) => { const p = find(id); return p ? p.email ?? (roleOf(p) || null) : null; };
  const href = (p: Part) => (p.path ? hrefOf(p.path) : undefined);
  const parts = (xs: Part[]) => xs.map((p) => ({ text: p.text, ltr: p.ltr, href: href(p) }));
  const rows: OperationRow[] = operations.map((o) => {
    const line = auditLine(o, { ...names, permission }, words, roleWords, personText);
    // a person the reader cannot resolve is «عضو», never «النظام»: «النظام» only when the operation names nobody
    const who = find(o.memberId) ?? find(o.userId), when = fmtWhen(o.occurredAt) ?? "";
    return {
      id: o.id, day: when.slice(0, 10), time: when.slice(11, 16), title: parts(line.title), notes: line.notes.map(parts),
      who: who ? roleOf(who) || t("someMember") : o.action.startsWith("support_") ? w("support") : o.memberId || o.userId ? t("someMember") : t("system"), email: who?.email ?? null,
      facts: [...line.facts, ...(line.more > 0 ? [{ label: "", value: w("more", { count: line.more }) }] : [])],
      documents: parts(line.documents), documentsMore: line.documentsMore > 0 ? w("docsMore", { count: line.documentsMore }) : null,
    };
  });
  const members = Object.entries(people.byUser).map(([id]) => ({ value: id, label: personText(id) ?? t("someMember") }));
  // a refused text is shown again in its field, with its error; a start after the end is the reports' sentence, at the end date
  const dateOf = (key: "from" | "to") => (invalid.includes(key)
    ? { defaultValue: "", defaultText: form[key], error: t("filter.badDate") }
    : { defaultValue: form[key], error: inverted && key === "to" ? errors("form.from.after_to") : undefined });
  return (
    <Stack gap="lg">
      <Card>
        <Form key={JSON.stringify(form)} action={base}>
          {Object.entries(keep).map(([k, v]) => <HiddenInput key={k} name={k} value={v} />)}
          <FilterBar dates>
            <Select label={w("typeFilter")} name="table" defaultValue={form.table}
              options={[{ value: "", label: t("filter.all") }, ...types.map((x) => ({ value: x, label: words(`type.${x}`) }))]} />
            <TextInput label={w("numberFilter")} name="number" dir="ltr" autoComplete="off" maxLength={60} defaultValue={form.number} />
            <Select label={t("filter.user")} name="user" defaultValue={form.user} options={[{ value: "", label: t("filter.everyone") }, ...members]} />
            <DateFilter label={t("filter.from")} name="from" {...dateOf("from")} />
            <DateFilter label={t("filter.to")} name="to" {...dateOf("to")} />
            <Button type="submit">{t("filter.apply")}</Button>
          </FilterBar>
        </Form>
      </Card>
      {inverted ? null : (
        <>
          {invalid.length > 0 ? <Alert tone="warning">{t("filter.ignored")}</Alert> : null}
          {rows.length === 0 ? <EmptyState>{firstHref ? t("emptyPage") : t("empty")}</EmptyState> : <OperationList rows={rows} />}
          <Pagination label={t("pages")} firstHref={firstHref} nextHref={nextHref} firstLabel={t("first")} nextLabel={t("next")} />
        </>
      )}
    </Stack>
  );
}
