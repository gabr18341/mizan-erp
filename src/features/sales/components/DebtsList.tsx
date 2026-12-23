import { getTranslations } from "next-intl/server";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { DataTable } from "@/components/ui/DataTable";
import { Actions } from "@/components/ui/layout";
import { Text } from "@/components/ui/text";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import type { ArAging, CustomerRow } from "@/types/sales";
import { money } from "./format";
import { RemindButton } from "./RemindButton";
import { collectHref, phoneFix } from "./customer-links";
import { BranchEmpty } from "@/components/BranchNote";
import type { BranchScope } from "@/lib/branch/list-scope";

/** The aging buckets by days PAST DUE (report_ar_aging, wave 1): not yet due, then 1–30, 31–60, 61–90, over 90. */
export const AGING_BUCKETS = ["not_due", "d0_30", "d31_60", "d61_90", "d90_plus"] as const;

/** «الديون» for the shop owner (PRD 04 §7): who owes, how much, since when, and a WhatsApp reminder for each. */
export async function DebtsList({ companyId, aging, phones, canCollect, canManageCustomers = false, canLink = false, back = null, branch, whole, reminderTemplate, scope: narrowed }: {
  /** the list is narrowed to the shell's branch: its empty state says so (rule R42) */
  scope?: BranchScope | null;
  companyId: string; aging: ArAging; phones: Map<string, CustomerRow>; canCollect: boolean; reminderTemplate?: string | null;
  /** sales.customers.manage: a missing phone links to the customer's phone field, back to `back` (nav round N1) */
  canManageCustomers?: boolean; back?: string | null;
  /** the shell's current branch: «حصّل» opens the payment in it (R42) */
  branch: string | null;
  /** with a branch chosen: the debts of every branch the member covers (null = not readable): what a reminder says; `aging` is that branch's part */
  whole?: ArAging | null;
  /** the member covers every branch (shell.allBranches): he can send the statement link */
  canLink?: boolean;
}) {
  const t = await getTranslations("sales.debts");
  const rows = aging.rows.filter((r) => r.balance > 0);
  // `canLink` = the member covers every branch; another's «whole» is his own branches
  const scope = t(canLink ? "scopeAll" : "scopeMine");
  const account = whole === undefined ? null : new Map((whole?.rows ?? []).map((r) => [r.customer_id, r]));
  /** what he owes in all; undefined = unknown (not read, or past the list's end): then no reminder is offered rather than a wrong figure */
  const owesOf = (r: ArAging["rows"][number]) => (account ? account.get(r.customer_id) ?? (whole && !whole.truncated ? { balance: 0, overdue: 0 } : undefined) : r);
  if (rows.length === 0) return <BranchEmpty scope={narrowed}>{t("empty")}</BranchEmpty>;
  return (
    <>
    {canLink ? null : <Alert tone="info">{t("noLinkNotice")}</Alert>}
    {aging.truncated ? <Alert tone="info">{t("truncated", { count: aging.rows.length })}</Alert> : null}
    <DataTable label={t("title")} rows={rows} rowKey={(r) => r.customer_id} rowAttrs={(r) => ({ "data-testid": `debt-${r.code}` })}
      rowState={(r) => (r.overdue > 0 ? "bad" : undefined)} columns={[
        { key: "customer", header: t("customer"), kind: "name", cell: (r) => <bdi>{r.name}</bdi> },
        { key: "balance", header: t("balance"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.balance, r.currency)}</bdi> },
        ...AGING_BUCKETS.map((b) => ({
          key: b, header: t(`age.${b}`), kind: "num" as const,
          cell: (r: ArAging["rows"][number]) => (r[b] > 0 ? <bdi dir="ltr" data-testid={`aging-${b}`}>{money(r[b], r.currency)}</bdi> : "—"),
        })),
        { key: "overdue", header: t("overdue"), kind: "num", cell: (r) => (r.overdue > 0 ? <bdi dir="ltr">{money(r.overdue, r.currency)}</bdi> : "—") },
        { key: "actions", header: t("remind"), kind: "actions", cell: (r) => { const owes = owesOf(r); return (
          <Actions>
            {/* the figure the message will quote, seen before it is sent */}
            {account && owes && owes.balance > 0 ? <Text variant="meta">{t("wholeOwes", { scope, amount: money(owes.balance, r.currency) })}{owes.overdue > 0 ? <>{" · "}{t("wholeOverdue", { amount: money(owes.overdue, r.currency) })}</> : null}</Text> : null}
            {!owes ? <Text variant="meta">{t("wholeUnknown", { scope })}</Text> : owes.balance <= 0 ? <Text variant="meta">{t("wholeSettled", { scope })}</Text> : <RemindButton template={reminderTemplate} companyId={companyId} customerId={r.customer_id} name={r.name} phone={phones.get(r.customer_id)?.whatsapp ?? phones.get(r.customer_id)?.phone ?? null} total={money(owes.balance, r.currency)} canLink={canLink} overdue={owes.overdue > 0 ? money(owes.overdue, r.currency) : ""}
              phoneFix={phoneFix(companyId, { id: r.customer_id, isCash: phones.get(r.customer_id)?.isCash ?? false, phoneIs: phones.get(r.customer_id)?.whatsapp ? "whatsapp" : undefined }, canManageCustomers, back)} />}
            <Button variant="ghost" href={hrefWithBranch(`/${companyId}/sales/customers/${r.customer_id}/statement`, branch)}>{t("statement")}</Button>
            {canCollect && (!owes || owes.balance > 0) ? <Button variant="ghost" href={hrefWithBranch(collectHref(companyId, r.customer_id, back), branch)}>{t("collect")}</Button> : null}
          </Actions>
        ); } },
      ]} />
    </>
  );
}
