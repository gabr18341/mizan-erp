import { getLocale, getTranslations } from "next-intl/server";
import { FixLink } from "@/components/ui/FixLink";
import { PageState } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { correctCountPath } from "@/lib/inventory/counts";
import { DataTable } from "@/components/ui/DataTable";
import { FactGrid } from "@/components/ui/FactGrid";
import type { Fact } from "@/components/ui/FactGrid";
import { Link } from "@/components/ui/Link";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Stack } from "@/components/ui/layout";
import { Heading, PageHeader, Text } from "@/components/ui/text";
import type { IssueActions as Allowed } from "@/lib/pos/sync-issues";
import type { IssueDetail, IssueNames, IssuePerson } from "@/types/pos-review";
import { fmtWhen } from "@/features/inventory/components/stock/stock-format";
import { IssueActions } from "./IssueActions";
import type { RetryLine } from "./IssueActions";
import { DeviceAmount } from "./DeviceAmount";
import { PERMISSION_KEY, codeText, objectionSentences, outcomeKey, outcomeTone, personText } from "./review-messages";
import { hrefWithBranch } from "@/lib/branch/current-branch";

type Rec = Record<string, unknown>;
const rec = (v: unknown): Rec => (v && typeof v === "object" && !Array.isArray(v) ? (v as Rec) : {});
const str = (v: unknown): string | null => (typeof v === "string" && v !== "" ? v : typeof v === "number" ? String(v) : null);
const list = (v: unknown): Rec[] => (Array.isArray(v) ? v.map(rec) : []);

/**
 * One POS sync issue: what it is, what the server objected to, the document exactly as the till sent it (selling figures only: the
 * payload has no cost and none is read), and the decision the server allows this member (IssueActions).
 */
export async function IssueView({ companyId, branch, issue, names, people, branchName, allowed, holders, retryRefs, boardHref, canOpenInvoice, canViewCost }: { /** the shell's current branch, kept by the links (R42) */ branch: string | null;
  companyId: string; issue: IssueDetail; names: IssueNames; people: Record<string, IssuePerson>; branchName: string;
  /** what the member may do (issueActions, from the shell's hints; the RPC decides) */
  allowed: Allowed;
  /** who may close the review at its branch when this member may not (null: not asked) */
  holders: string[] | null;
  /** a retry's pickers: the active customers and the branch's sales warehouse (null: no retry for this member) */
  retryRefs: { customers: { id: string; label: string; isCash: boolean }[]; warehouseId: string | null } | null;
  boardHref: string;
  /** the member may open a sales invoice (salesCreate / salesPost / customersView): the links to it are shown only then (round 1, m11) */
  canOpenInvoice: boolean;
  canViewCost: boolean;
}) {
  const [t, ts, tc, tm, roles, te, locale] = await Promise.all([
    getTranslations("sales.posReview"), getTranslations("sales"), getTranslations("pos.sync.codes"), getTranslations("sales.methods"),
    getTranslations("roles"), getTranslations("errors"), getLocale(),
  ]);
  const p = issue.devicePayload;
  const doc = t(`doc.${issue.docType}`);
  const who = (id: string | null | undefined) => personText(people, id, roles);
  const itemName = (id: unknown) => {
    const i = typeof id === "string" ? names.items[id] : undefined;
    return i ? `${locale === "en" && i.nameEn ? i.nameEn : i.nameAr} (${i.code})` : "—";
  };
  const unitName = (id: unknown) => {
    const u = typeof id === "string" ? names.itemUnits[id] : undefined;
    return u ? (locale === "en" && u.nameEn ? u.nameEn : u.nameAr) : "—";
  };
  const batchName = (id: unknown) => {
    const b = typeof id === "string" ? names.batches[id] : undefined;
    return b ? b.batchNo : t("detail.batchAuto");
  };
  // the till's figures as it sent them: a malformed one is shown raw and flagged, never as 0 (round 1, I-2)
  const invalid = t("detail.invalidAmount");
  const sdg = (v: unknown) => <DeviceAmount value={v} invalidLabel={invalid} />;
  // T014: the count this sale was made before, and the way to count its items again
  const beforeCount = rec(list(rec(issue.errorDetail).warnings).find((w) => w.code === "SALE_BEFORE_COUNT")?.detail);
  const lateItems = [...new Set(list(beforeCount.counts).flatMap((c) => list(c.items)).map((i) => str(i.item_id)).filter((i): i is string => !!i))];
  const objections = objectionSentences(tc, t, te, issue.kind, issue.codes, issue.errorDetail);
  const outcome = t(outcomeKey(issue));

  const facts: Fact[] = [
    { label: t("detail.kind"), icon: "info", value: t(`kind.${issue.kind}`), tone: issue.kind === "rejected" ? "warn" : undefined },
    { label: t("detail.terminal"), icon: "terminal", value: <bdi>{issue.terminal ?? "—"}</bdi> },
    { label: t("detail.branch"), icon: "store", value: <bdi>{branchName}</bdi> },
    { label: t("detail.cashier"), icon: "user", value: <bdi dir="ltr">{who(issue.cashierMemberId ?? issue.shift?.cashierMemberId)}</bdi> },
    { label: t("detail.uploader"), icon: "upload", value: <bdi dir="ltr">{who(issue.uploaderMemberId)}</bdi> },
    { label: t("detail.time"), icon: "clock", value: <bdi dir="ltr">{fmtWhen(issue.createdAt)}</bdi> },
    ...(issue.status !== "open" ? [
      { label: t("detail.resolvedBy"), icon: "check" as const, value: <bdi dir="ltr">{who(issue.resolvedByMemberId)}</bdi>, hint: outcome },
      { label: t("detail.resolvedAt"), icon: "clock" as const, value: <bdi dir="ltr">{fmtWhen(issue.resolvedAt)}</bdi> },
      ...(issue.resolutionNote ? [{ label: t("detail.note"), icon: "message" as const, value: <bdi>{issue.resolutionNote}</bdi> }] : []),
    ] : []),
  ];

  const shiftFact = (): Fact => ({
    label: t("detail.shift"), icon: "clock",
    value: !issue.shift ? t("detail.shiftUnknown")
      : issue.shift.status === "closed" ? t("detail.shiftClosed", { time: fmtWhen(issue.shift.closedAt) ?? "" }) : t("detail.shiftOpen", { time: fmtWhen(issue.shift.openedAt) ?? "" }),
  });

  let asSent;
  if (issue.docType === "invoice") {
    const lines = list(p.lines);
    const totals = rec(p.totals);
    const rate = rec(p.rate_used);
    const customer = typeof p.customer_id === "string" ? names.customers[p.customer_id] : undefined;
    asSent = (
      <Stack>
        <FactGrid columns={3} items={[
          { label: t("detail.number"), icon: "receipt", value: <bdi dir="ltr">{str(p.number) ?? "—"}</bdi> },
          { label: t("detail.deviceTime"), icon: "calendar", value: <bdi dir="ltr">{fmtWhen(str(p.client_created_at)) ?? "—"}</bdi> },
          { label: t("detail.customer"), icon: "user", value: <bdi>{customer ? `${customer.name} (${customer.code})` : p.customer_id ? "—" : t("detail.noCustomer")}</bdi> },
          shiftFact(),
          ...(typeof p.approver_member_id === "string" ? [{ label: t("detail.approver"), icon: "shield" as const, value: <bdi dir="ltr">{who(p.approver_member_id)}</bdi> }] : []),
          ...(str(rate.USD) ? [{ label: t("detail.rate"), icon: "swap" as const, value: <bdi dir="ltr">{str(rate.USD)}</bdi> }] : []),
        ]} />
        <Heading>{t("detail.lines")}</Heading>
        <DataTable label={t("detail.lines")} rows={lines.map((v, i) => ({ v, i }))} rowKey={(l) => String(l.i)} columns={[
          { key: "item", header: t("detail.item"), kind: "name", cell: ({ v: l }) => <bdi>{itemName(l.item_id)}</bdi> },
          { key: "unit", header: t("detail.unit"), cell: ({ v: l }) => <bdi>{unitName(l.item_unit_id)}</bdi> },
          { key: "batch", header: t("detail.batch"), hidden: !lines.some((l) => typeof l.batch_id === "string"), cell: ({ v: l }) => <bdi dir="ltr">{batchName(l.batch_id)}</bdi> },
          { key: "qty", header: t("detail.qty"), kind: "num", cell: ({ v: l }) => <DeviceAmount value={l.qty} quantity invalidLabel={invalid} /> },
          { key: "price", header: t("detail.price"), kind: "num", cell: ({ v: l }) => sdg(l.unit_price) },
          { key: "discount", header: t("detail.discount"), kind: "num", cell: ({ v: l }) => sdg(l.discount) },
          { key: "tax", header: t("detail.tax"), kind: "num", cell: ({ v: l }) => sdg(l.tax_amount) },
          { key: "total", header: t("detail.lineTotal"), kind: "num", cell: ({ v: l }) => sdg(l.line_total) },
        ]} />
        <Heading>{t("detail.totals")}</Heading>
        <FactGrid columns={4} items={[
          { label: t("detail.subtotal"), value: sdg(totals.subtotal) },
          { label: t("detail.discountTotal"), value: sdg(totals.discount_total), hint: str(p.discount) && p.discount !== "0" && p.discount !== 0 ? <>{t("detail.invoiceDiscount")}: {sdg(p.discount)}</> : undefined },
          { label: t("detail.taxTotal"), value: sdg(totals.tax_total) },
          { label: t("detail.total"), value: sdg(totals.total) },
        ]} />
        <Heading>{t("detail.payments")}</Heading>
        <DataTable label={t("detail.payments")} rows={list(p.payments).map((v, i) => ({ v, i }))} rowKey={(x) => String(x.i)} columns={[
          { key: "method", header: t("detail.method"), kind: "name", cell: ({ v: x }) => (typeof x.method === "string" && tm.has(x.method) ? tm(x.method) : "—") },
          { key: "amount", header: t("detail.amount"), kind: "num", cell: ({ v: x }) => <DeviceAmount value={x.amount} currency={x.currency === "USD" ? "USD" : "SDG"} invalidLabel={invalid} /> },
          { key: "ref", header: t("detail.reference"), cell: ({ v: x }) => (str(x.reference) ? <bdi dir="ltr">{str(x.reference)}</bdi> : "") },
        ]} />
        {str(p.change_due) && p.change_due !== "0" && p.change_due !== 0 ? <Text variant="meta">{t("detail.change")}: {sdg(p.change_due)}</Text> : null}
      </Stack>
    );
  } else if (issue.docType === "shift") {
    asSent = <FactGrid columns={3} items={[
      { label: t("detail.cashier"), icon: "user", value: <bdi dir="ltr">{who(str(p.cashier_member_id))}</bdi> },
      { label: t("detail.openedAt"), icon: "clock", value: <bdi dir="ltr">{fmtWhen(str(p.opened_at)) ?? "—"}</bdi> },
      { label: t("detail.openingCash"), icon: "cash", value: sdg(p.opening_cash) },
    ]} />;
  } else if (issue.docType === "cash_movement") {
    const acc = typeof p.counter_account_id === "string" ? names.accounts[p.counter_account_id] : undefined;
    asSent = <FactGrid columns={3} items={[
      { label: t("detail.movementKind"), icon: "swap", value: p.kind === "in" ? t("detail.movementIn") : t("detail.movementOut") },
      { label: t("detail.amount"), icon: "cash", value: sdg(p.amount) },
      { label: t("detail.counterAccount"), icon: "ledger", value: <bdi>{acc ? `${acc.code} · ${acc.nameAr}` : "—"}</bdi> },
      { label: t("detail.movementReason"), icon: "message", value: <bdi>{str(p.reason) ?? "—"}</bdi> },
      { label: t("detail.deviceTime"), icon: "clock", value: <bdi dir="ltr">{fmtWhen(str(p.created_at)) ?? "—"}</bdi> },
      shiftFact(),
    ]} />;
  } else {
    asSent = <FactGrid columns={3} items={[
      { label: t("detail.closedAt"), icon: "clock", value: <bdi dir="ltr">{fmtWhen(str(p.closed_at)) ?? "—"}</bdi> },
      { label: t("detail.countedCash"), icon: "cash", value: sdg(p.counted_cash) },
      { label: t("detail.expectedCash"), icon: "cash", value: sdg(p.expected_cash) },
      shiftFact(),
    ]} />;
  }

  const retryLines: RetryLine[] = issue.docType === "invoice" ? list(p.lines).map((l, index) => ({
    index, itemId: str(l.item_id) ?? "", itemUnitId: str(l.item_unit_id) ?? "", batchId: str(l.batch_id),
    itemLabel: itemName(l.item_id), unitLabel: unitName(l.item_unit_id),
    trackBatches: typeof l.item_id === "string" ? names.items[l.item_id]?.trackBatches ?? null : null,
    units: Object.entries(names.itemUnits).filter(([, u]) => u.itemId === l.item_id).map(([id]) => ({ id, label: unitName(id) })),
  })) : [];

  return (
    <Stack gap="lg">
      <PageHeader eyebrow={ts("eyebrow")}
        title={issue.number ? t("detail.title", { doc, number: issue.number }) : t("detail.titleNoNumber", { doc })}
        actions={<StatusBadge tone={outcomeTone(issue)}>{issue.status === "open" ? t("status.open") : outcome}</StatusBadge>} />
      <FactGrid columns={3} items={facts} />
      {issue.invoiceId && canOpenInvoice ? (
        <Link tap href={hrefWithBranch(`/${companyId}/sales/invoices/${issue.invoiceId}`, branch)}>{t("detail.openInvoice", { number: issue.number ?? "" })}</Link>
      ) : null}
      <Stack>
        <Heading>{t("detail.objection")}</Heading>
        <PageState tone={issue.kind === "rejected" ? "error" : "warning"}
          // a device sale took stock below zero (NEGATIVE_STOCK_SOLD): the stock is put right with a receipt or a count (nav N3)
          action={lateItems.length && issue.status === "open" && !allowed.missing.includes("inventory.count.post") ? <Button variant="ghost" href={hrefWithBranch(`/${companyId}/${correctCountPath({ warehouseId: str(beforeCount.warehouse_id) ?? "", items: lateItems.map((itemId) => ({ itemId })) })}`, branch)}>{t("detail.correctCount")}</Button>
            : issue.codes.includes("NEGATIVE_STOCK_SOLD") ? <><FixLink fix={{ id: "stockIn" }} /><FixLink fix={{ id: "stockCount" }} /></> : undefined}>
          {objections.join(" ")}
        </PageState>
      </Stack>
      <Stack>
        <Heading>{t("detail.asSent")}</Heading>
        <Text variant="meta">{t("detail.asSentHint")}</Text>
        <Card>{asSent}</Card>
      </Stack>
      {/* mounted also once closed: after an action the page is re-rendered and the outcome stays said here */}
      <IssueActions open={issue.status === "open"} companyId={companyId} issueId={issue.id} docType={issue.docType} kind={issue.kind} branchId={issue.branchId}
          allowed={allowed} conflict={issue.errorCode === "CLIENT_UUID_CONFLICT"} uploader={who(issue.uploaderMemberId)}
          codesText={issue.codes.map((c) => codeText(tc, c, issue.kind === "review")).join(" ")}
          missing={allowed.missing.map((m) => t(`perm.${PERMISSION_KEY[m] ?? "posSyncResolve"}`))} holders={holders}
          lines={retryLines} customers={retryRefs?.customers ?? []} warehouseId={retryRefs?.warehouseId ?? null}
          customerId={typeof p.customer_id === "string" ? p.customer_id : null}
          customerLabel={typeof p.customer_id === "string" && names.customers[p.customer_id] ? `${names.customers[p.customer_id].name} (${names.customers[p.customer_id].code})` : null}
          number={str(p.number) ?? ""} boardHref={boardHref} canOpenInvoice={canOpenInvoice} canViewCost={canViewCost} />
    </Stack>
  );
}
