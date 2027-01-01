import { getTranslations } from "next-intl/server";
import { Alert } from "@/components/ui/Alert";
import { DataTable } from "@/components/ui/DataTable";
import { FactGrid } from "@/components/ui/FactGrid";
import { Link } from "@/components/ui/Link";
import { Stack } from "@/components/ui/layout";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Heading, PageHeader, Text } from "@/components/ui/text";
import { BranchEmpty } from "@/components/BranchNote";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import type { BranchScope } from "@/lib/branch/list-scope";
import type { ClaimDetail, ClaimList, ClaimRow, ClaimStatus } from "@/types/claims";
import { ClaimActions } from "./ClaimButtons";
import { day, money, qty } from "./format";

const tone = (s: ClaimStatus) => (s === "open" ? "draft" : s === "settled" ? "posted" : "cancelled");
/** Whole days from a claim to today: how long the supplier has owed an answer. */
export const claimAge = (date: string, today: string) => Math.max(0, Math.round((Date.parse(today) - Date.parse(date)) / 86_400_000));

type Shown = { companyId: string; /** the shell's current branch, kept by the links (R42) */ branch: string | null; rows: ClaimRow[]; today: string; /** who is signed in: whose unanswered requests are kept */ userId: string | null; /** may answer and cancel */ canAct: boolean };

/** Claims as a table: what was asked for, what is still open, and what can be done. `of`: on the page of its invoice the supplier and the invoice are known. */
export async function ClaimsTable({ companyId, branch, rows, today, userId, canAct, items, onInvoice = false, label }: Shown & { items?: Record<string, string>; onInvoice?: boolean; label: string }) {
  const t = await getTranslations("purchases.claims");
  // the amount a supplier answers for is without tax, everywhere on these pages; where there is a tax the headings say so
  const taxed = rows.some((r) => r.tax > 0);
  return (
    <DataTable label={label} rows={rows} rowKey={(r) => r.id} rowState={(r) => (r.status === "cancelled" ? "inactive" : undefined)} rowAttrs={(r) => ({ "data-testid": `claim-${r.number}` })} columns={[
      { key: "number", header: t("number"), kind: "name", cell: (r) => <Link href={hrefWithBranch(`/${companyId}/purchases/claims/${r.id}`, branch)}><bdi dir="ltr">{r.number}</bdi></Link> },
      { key: "invoice", header: t("invoice"), hidden: onInvoice, cell: (r) => <Link href={hrefWithBranch(`/${companyId}/purchases/invoices/${r.invoiceId}`, branch)}><bdi dir="ltr">{r.invoiceNumber ?? "—"}</bdi></Link> },
      { key: "date", header: t("date"), cell: (r) => <bdi dir="ltr">{day(r.date)}</bdi> },
      { key: "age", header: t("age"), kind: "num", hidden: !rows.some((r) => r.status === "open"), cell: (r) => (r.status === "open" ? t("days", { count: claimAge(r.date, today) }) : "—") },
      { key: "amount", header: t(taxed ? "amountNet" : "amount"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.amount, r.currency)}</bdi> },
      { key: "tax", header: t("tax"), kind: "num", hidden: !taxed, cell: (r) => <bdi dir="ltr">{money(r.tax, r.currency)}</bdi> },
      // a cancelled claim asks for nothing any more
      { key: "open", header: t(taxed ? "openNet" : "open"), kind: "num", cellTestId: (r) => `claim-open-${r.number}`, cell: (r) => (r.status === "cancelled" ? "—" : <bdi dir="ltr">{money(r.open, r.currency)}</bdi>) },
      { key: "status", header: t("status"), cell: (r) => <StatusBadge tone={tone(r.status)}>{t(`state.${r.status}`)}</StatusBadge> },
      { key: "do", header: t("actions"), kind: "actions", hidden: !canAct, cell: (r) => <ClaimActions companyId={companyId} userId={userId} claim={r} items={items} /> },
    ]} />
  );
}

/** «المطالبات» of a company: by supplier, his oldest first, with what he still has to answer in his currency. */
export async function ClaimsBySupplier({ scope, total, open, ...p }: Shown & { scope?: BranchScope | null; /** how many there are; the rows are the first of them */ total: number; open: ClaimList["open"] }) {
  const t = await getTranslations("purchases.claims");
  if (p.rows.length === 0) return <BranchEmpty scope={scope}>{t("empty")}</BranchEmpty>;
  // a supplier is asked in each currency apart: amounts are never summed across currencies
  const groups = new Map<string, ClaimRow[]>();
  for (const r of [...p.rows].sort((a, b) => a.date.localeCompare(b.date))) { const k = `${r.supplierId}:${r.currency}`; groups.set(k, [...(groups.get(k) ?? []), r]); }
  return (
    <Stack gap="lg">
      {total > p.rows.length ? <Alert tone="info">{t("partial", { shown: p.rows.length, total })}</Alert> : null}
      {[...groups].sort(([, a], [, b]) => a[0].supplierName.localeCompare(b[0].supplierName, "ar") || a[0].currency.localeCompare(b[0].currency)).map(([key, rows]) => (
        <Stack key={key}>
          <Heading><Link href={hrefWithBranch(`/${p.companyId}/purchases/suppliers/${rows[0].supplierId}`, p.branch)}><bdi>{rows[0].supplierName}</bdi></Link></Heading>
          <OpenTotal of={open[key]} currency={rows[0].currency} name={rows[0].supplierName} />
          <ClaimsTable {...p} rows={rows} label={rows[0].supplierName} />
        </Stack>
      ))}
    </Stack>
  );
}

/** What a supplier still has to answer, of ALL his claims in this currency: before tax as the columns are, and the tax that goes with it. */
async function OpenTotal({ of, currency, name }: { of: { amount: string; tax: string } | undefined; currency: ClaimRow["currency"]; name: string }) {
  const t = await getTranslations("purchases.claims");
  const taxed = !!of && Number(of.tax) > 0;
  return (
    <Text variant="meta">{t(taxed ? "openTotalNet" : "openTotal")}: <bdi dir="ltr" data-testid={`claims-open-${name}`}>{money(of?.amount ?? 0, currency)}</bdi>
      {taxed ? <> · {t("openTotalTax")}: <bdi dir="ltr" data-testid={`claims-open-tax-${name}`}>{money(of.tax, currency)}</bdi></> : null}</Text>
  );
}

/** One claim: what was claimed and why, and every answer of the supplier. */
export async function ClaimView({ companyId, userId, branch, claim, items, canAct, today }: { companyId: string; userId: string | null; branch: string | null; claim: ClaimDetail; items: Record<string, string>; canAct: boolean; today: string }) {
  const t = await getTranslations("purchases.claims");
  const cur = claim.currency;
  const taxed = claim.tax > 0;
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("titleOf", { number: claim.number })} actions={<StatusBadge tone={tone(claim.status)}>{t(`state.${claim.status}`)}</StatusBadge>} />
      {claim.status === "cancelled" ? <Alert tone="warning">{t("cancelledNotice", { reason: claim.cancelReason ?? "" })}</Alert> : null}
      <FactGrid columns={3} items={[
        { label: t("supplier"), icon: "user", value: <Link href={hrefWithBranch(`/${companyId}/purchases/suppliers/${claim.supplierId}`, branch)}><bdi>{claim.supplierName}</bdi></Link> },
        { label: t("invoice"), icon: "receipt", value: <Link href={hrefWithBranch(`/${companyId}/purchases/invoices/${claim.invoiceId}`, branch)}><bdi dir="ltr">{claim.invoiceNumber ?? "—"}</bdi></Link> },
        { label: t("date"), icon: "calendar", value: <bdi dir="ltr">{day(claim.date)}</bdi>, hint: claim.status === "open" ? t("days", { count: claimAge(claim.date, today) }) : undefined },
        { label: t(taxed ? "amountNet" : "amount"), icon: "wallet", value: <bdi dir="ltr" data-testid="claim-amount">{money(claim.amount, cur)}</bdi>, hint: taxed ? t("plusTax", { tax: money(claim.tax, cur) }) : undefined },
        ...(claim.freight > 0 ? [{ label: t("freightPart"), icon: "truck" as const, value: <bdi dir="ltr" data-testid="claim-freight">{money(claim.freight, cur)}</bdi>, hint: t("freightRate") }] : []),
        ...(claim.status === "cancelled" ? [] : [{ label: t(taxed ? "openNet" : "open"), icon: "clock" as const, hint: claim.openTax > 0 ? t("plusTax", { tax: money(claim.openTax, cur) }) : undefined, value: <bdi dir="ltr" data-testid="claim-open">{money(claim.open, cur)}</bdi>, tone: claim.open > 0 ? "warn" as const : undefined }]),
      ]} />
      <Stack>
        <Heading>{t("lines")}</Heading>
        <DataTable label={t("lines")} rows={claim.freight > 0 ? [...claim.lines, null] : claim.lines} rowKey={(l) => (l ? String(l.lineNo) : "freight")} columns={[
          { key: "item", header: t("item"), kind: "name", cell: (l) => (l ? <bdi>{l.itemName}</bdi> : t("freightLine")) },
          { key: "qty", header: t("qty"), kind: "num", cell: (l) => (l ? <bdi dir="ltr">{`${qty(l.qty)} ${l.unitName}`}</bdi> : "—") },
          { key: "reason", header: t("reason"), cell: (l) => (l ? t(`reasonName.${l.reason}`) : "—") },
          { key: "net", header: t(taxed ? "amountNet" : "amount"), kind: "num", cell: (l) => <bdi dir="ltr">{money(l ? l.net : claim.freight, cur)}</bdi> },
          { key: "tax", header: t("tax"), kind: "num", hidden: !taxed, cell: (l) => <bdi dir="ltr">{money(l?.tax ?? 0, cur)}</bdi> },
        ]} />
      </Stack>
      <Stack>
        <Heading>{t("answers")}</Heading>
        {claim.settlements.length === 0 ? <Text variant="meta">{t(claim.amount > 0 ? "noAnswer" : "nothingToAnswer")}</Text> : (
          <DataTable label={t("answers")} rows={claim.settlements} rowKey={(s) => s.id} rowState={(s) => (s.cancelled ? "inactive" : undefined)} rowAttrs={(s) => ({ "data-testid": `answer-${s.lineNo}` })} columns={[
            { key: "said", header: t("supplierSaid"), kind: "name", cell: (s) => <StatusBadge tone={s.cancelled ? "cancelled" : s.outcome === "accepted" ? "posted" : "neutral"}>{s.cancelled ? t("answerCancelled", { answer: t(`said.${s.outcome}`) }) : t(`said.${s.outcome}`)}</StatusBadge> },
            { key: "date", header: t("date"), cell: (s) => <bdi dir="ltr">{day(s.date)}</bdi> },
            { key: "amount", header: t(taxed ? "amountNet" : "amount"), kind: "num", cell: (s) => <bdi dir="ltr">{money(s.amount, cur)}</bdi> },
            { key: "tax", header: t("tax"), kind: "num", hidden: !taxed, cell: (s) => <bdi dir="ltr">{money(s.tax, cur)}</bdi> },
            { key: "freight", header: t("freightOf"), kind: "num", hidden: !claim.settlements.some((s) => s.freight > 0), cell: (s) => <bdi dir="ltr">{money(s.freight, cur)}</bdi> },
            { key: "note", header: t("creditNote"), cell: (s) => (s.returnId && s.returnNumber ? <Link href={hrefWithBranch(`/${companyId}/purchases/returns/${s.returnId}`, branch)}><bdi dir="ltr">{s.returnNumber}</bdi></Link> : "—") },
            { key: "ref", header: t("supplierRef"), hidden: !claim.settlements.some((s) => s.supplierRef), cell: (s) => (s.supplierRef ? <bdi dir="ltr">{s.supplierRef}</bdi> : "—") },
          ]} />
        )}
      </Stack>
      {claim.notes ? <Text variant="meta">{claim.notes}</Text> : null}
      {canAct ? <ClaimActions companyId={companyId} userId={userId} claim={claim} items={items} /> : null}
    </Stack>
  );
}
