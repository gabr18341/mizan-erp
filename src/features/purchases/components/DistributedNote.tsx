// The word of a distribution on the expense's own page (T013 PR 4a). A file of its own: those pages have no room for the buttons of Distributions.tsx.
import { getTranslations } from "next-intl/server";
import { Alert } from "@/components/ui/Alert";
import { Link } from "@/components/ui/Link";
import { Text } from "@/components/ui/text";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import type { EntryDistributions } from "@/types/distributions";
import { money } from "./format";

/** On the page of a voucher or a journal: how much of it was distributed, and over which shipments. Text alone. */
export async function DistributedNote({ companyId, branch, of }: { companyId: string; /** the shell's, kept by the links */ branch: string | null; /** "unread": not read now */ of: EntryDistributions | "unread" }) {
  const t = await getTranslations("purchases.distributions");
  if (of === "unread") return <Alert tone="warning">{t("unread")}</Alert>;
  return (
    <Alert tone="info">
      <span data-testid="distributed-note">{t("ofExpense", { distributed: money(of.distributed), remaining: money(of.remaining) })}</span>
      {of.rows.map((r) => <Text key={r.number}><bdi dir="ltr">{r.number}</bdi> · {r.invoiceId ? <Link href={hrefWithBranch(`/${companyId}/purchases/invoices/${r.invoiceId}`, branch)}><bdi dir="ltr">{r.invoiceNumber}</bdi></Link> : t("otherShipment")} · <bdi dir="ltr">{money(r.amount)}</bdi></Text>)}
    </Alert>
  );
}
