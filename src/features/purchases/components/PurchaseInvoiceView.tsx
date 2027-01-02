import { getLocale, getTranslations } from "next-intl/server";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { DataTable } from "@/components/ui/DataTable";
import { FactGrid } from "@/components/ui/FactGrid";
import { Link } from "@/components/ui/Link";
import { Actions, NoPrint, Stack } from "@/components/ui/layout";
import { PrintAction } from "@/components/ui/PrintAction";
import { PrintDocument, PrintHeading, PrintTable } from "@/components/ui/PrintDocument";
import { amountWords, partyRows } from "@/components/print-letterhead";
import type { Letterhead } from "@/components/print-letterhead";
import { moneyOn, paperCurrency } from "@/lib/print/money";
import { parseUnits, unitsToFixed } from "@/lib/money/decimal-text";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Heading, PageHeader, Text } from "@/components/ui/text";
import { DocumentAttachments } from "@/features/attachments/components/DocumentAttachments";
import type { DocumentAttachment } from "@/types/attachments";
import type { InvoiceOpen, PurchaseInvoiceDetail } from "@/types/purchases";
import { DEBT_PARAM, fractionToPercent, invoiceDueShown, warehouseNames, warehousesDiffer } from "../purchase-model";
import type { ClaimFigures, ClaimImport, ClaimRow } from "@/types/claims";
import type { DistributionRow } from "@/types/distributions";
import { CloseRestButton } from "./ClaimButtons";
import { ClaimsTable } from "./ClaimsView";
import { DistributionsSection, ImportCard } from "./Distributions";
import type { OpensExpense } from "./Distributions";
import { InvoiceDocActions } from "./InvoiceDocActions";
import { ReceiptBadge } from "./ReceiptBadge";
import { receiveHref } from "@/lib/inventory/receipt-links";
import { day, money, qty } from "./format";
import { PartyIdentityHint } from "@/components/PartyIdentityHint";
import { hasPartyIdentity } from "@/types/party";
import { AT_PARAM, hrefWithBranch } from "@/lib/branch/current-branch";

/** One purchase invoice: its figures in its currency (and pounds), the items with their discount as a percent, the extra costs, the payments. */
export async function PurchaseInvoiceView({ companyId, branch, inv, owed, can, usdRate, today, letterhead, attachments, claims = [], claimBasis, distributions = [], opens = { journals: false, vouchers: false, bills: false }, may = { pay: false, rate: false }, userId = null }: {
  /** the shell's current branch, kept by the links (R42) */
  branch: string | null;
  /** what is still owed on it now (purchasesService.invoiceOpen) */
  owed: InvoiceOpen;
  /** T013: what was claimed of it from the supplier */
  claims?: ClaimRow[];
  /** of an import with something still to come: what a claim with its freight asks is reckoned from it (T013 PR 5a) */
  claimBasis?: { lines: Record<string, ClaimFigures>; credit: ClaimImport["credit"]; kept: boolean } | null;
  /** T013 PR 4a: the expenses distributed over it, and which of their pages he may open */
  distributions?: DistributionRow[] | null; opens?: OpensExpense; /** in the distribution window: pay a new expense from a box; type a rate */ may?: { pay: boolean; rate: boolean };
  /** who is signed in: whose unanswered requests are kept */
  userId?: string | null;
  companyId: string; inv: PurchaseInvoiceDetail; usdRate: string | null;
  /** today in the company's zone: an automatic draft without a date is due from the day of its post (with or without terms) */
  today: string;
  can: { post: boolean; cancel: boolean; prices: boolean; items: boolean; returns: boolean; pay: boolean; /** T013: may receive goods */ receive?: boolean };
  /** T009: the files attached to it, and whether this member may add and remove */
  attachments?: { files: DocumentAttachment[] | null; add: boolean; remove: boolean };
  /** unified printing: the company's letterhead (identity and logo) on the printed invoice */
  letterhead: Letterhead;
}) {
  const [t, tc, tr, ts, tp, tk, locale] = await Promise.all([getTranslations("purchases.invoice"), getTranslations("purchases.claims"), getTranslations("purchases.receipt"), getTranslations("purchases.status"), getTranslations("printDoc"), getTranslations("inventoryCost.shipment"), getLocale()]);
  const en = locale === "en";
  const pm = moneyOn(en);
  const cur = inv.currency;
  const box = (id: string | null) => (id ? inv.boxNames[id] : undefined) ?? "—";
  const posted = inv.status === "posted";
  const open = owed.state === "known" ? owed.open : null;
  // paid, returned or set off since the post: what the post left on the supplier's account less what is still open
  const cents = (v: number | string) => parseUnits(String(v), 2) ?? BigInt(0);
  const settled = open === null ? BigInt(0) : cents(inv.balanceDue) - cents(open);
  // goods went back, and the rest of this invoice did not fall by all their worth: the return went to an older debt (the app's rule)
  const returned = inv.lines.reduce((s, l) => s + (l.baseQty > 0 ? Math.round((l.lineTotal * 100 * (inv.returnedBase[l.id] ?? 0)) / l.baseQty) : 0), 0);
  const returnElsewhere = open !== null && cents(open) > BigInt(0) && returned > 0 && settled + BigInt(inv.lines.length) < BigInt(returned);
  const discounted = inv.lines.some((l) => l.discount > 0);
  const taxed = inv.lines.some((l) => l.taxAmount !== 0);
  // T013: the goods went into other warehouses than the invoice's: named above, and on each line
  const split = warehousesDiffer(inv);
  const warehouse = split ? warehouseNames(inv).join(en ? ", " : "، ") : inv.warehouseName;
  // T013: received by receipt notes, so its goods and its returns are apart from it
  const later = inv.receiptMode === "later";
  const waits = posted && later && inv.lines.some((l) => (l.receipt?.open ?? 0) > 0);
  const due = invoiceDueShown(inv, inv.supplierTermsDays, today);
  const words = await amountWords(inv.total, cur);
  // what every sheet says beside its page number: the number, and the status of an invoice that is not in force
  const running = [inv.status === "posted" ? null : ts(inv.status), inv.number ?? inv.supplierInvoiceNo].filter(Boolean).join(" · ");
  return (
    <Stack gap="lg">
      <NoPrint>
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={inv.number ? t("title", { number: inv.number }) : t("draftTitle")}
        actions={<><StatusBadge tone={inv.status === "posted" ? "posted" : inv.status === "cancelled" ? "cancelled" : "draft"}>{ts(inv.status)}</StatusBadge>{inv.receipt ? <ReceiptBadge state={inv.receipt} /> : null}<PrintAction label={tp("print")} paper="a4" scope="document" running={running} /></>} />
      {inv.status === "cancelled" ? <Alert tone="warning">{t("cancelledNotice", { reason: inv.cancelReason ?? "" })}</Alert> : null}
      <FactGrid columns={3} items={[
        { label: t("supplier"), icon: "user", value: <Link href={hrefWithBranch(`/${companyId}/purchases/suppliers/${inv.supplierId}`, branch)}><bdi>{inv.supplierName}</bdi></Link>,
          hint: hasPartyIdentity(inv.partyIdentity) ? <PartyIdentityHint identity={inv.partyIdentity} /> : undefined },
        { label: t("invoiceDate"), icon: "calendar", value: <bdi dir="ltr">{day(inv.invoiceDate ?? inv.createdAt)}</bdi> },
        // M2: the stored due date; an automatic draft: the date its post would set (today + 0 days without a date or terms), marked automatic;
        // posted without one (a supplier without terms at its post): its invoice date + his terms now, as the aging counts it; a cancelled draft: none
        { label: t("dueDate"), icon: "calendar", value: due.date ? <bdi dir="ltr" data-testid="pinv-due">{day(due.date)}</bdi> : "—",
          hint: due.auto && due.date ? t("dueAutoTag") : inv.knownDueDate && !inv.dueDate ? t("dueFromSupplier") : undefined },
        ...(inv.supplierInvoiceDate ? [{ label: t("supplierInvoiceDate"), icon: "calendar" as const, value: <bdi dir="ltr" data-testid="pinv-supplier-date">{day(inv.supplierInvoiceDate)}</bdi> }] : []),
        { label: t("supplierInvoiceNo"), icon: "receipt", value: inv.supplierInvoiceNo ? <bdi dir="ltr">{inv.supplierInvoiceNo}</bdi> : "—" },
        { label: t("warehouse"), icon: "warehouse", value: <bdi>{warehouse}</bdi> },
        ...(later && inv.status !== "cancelled" ? [{ label: tr("legend"), icon: "truck" as const, value: tr("later"), hint: inv.expectedArrivalDate ? <>{tr("expected")}: <bdi dir="ltr">{day(inv.expectedArrivalDate)}</bdi></> : undefined }] : []),
        { label: t("total"), icon: "wallet", value: <bdi dir="ltr" data-testid="pinv-total">{money(inv.total, cur)}</bdi> },
        { label: t("owed"), icon: "bank", value: owed.state === "unknown" ? <span data-testid="pinv-owed">{t("owedFailed")}</span> : open === null ? <span data-testid="pinv-owed">—</span> : <bdi dir="ltr" data-testid="pinv-owed">{money(open, cur)}</bdi>,
          tone: Number(open) > 0 ? "warn" : undefined, hint: owed.state === "unknown" ? t("owedFailedHint") : posted && open === null ? t("owedUnknown") : returnElsewhere ? t("returnElsewhere") : undefined },
        ...(cur === "USD" && inv.exchangeRate ? [{ label: t("rateUsed"), icon: "swap" as const, value: <bdi dir="ltr">{String(inv.exchangeRate)}</bdi>,
          hint: inv.totalBase !== null ? money(inv.totalBase, "SDG") : undefined }] : []),
        ...(inv.orderId ? [{ label: t("order"), icon: "clipboard" as const, value: <Link href={hrefWithBranch(`/${companyId}/purchases/orders/${inv.orderId}`, branch)}><bdi dir="ltr">{inv.orderNumber ?? ""}</bdi></Link> }] : []),
      ]} />
      <Stack>
        <Heading>{t("items")}</Heading>
        <DataTable label={t("items")} rows={inv.lines} rowKey={(l) => l.id} columns={[
          { key: "item", header: t("item"), kind: "name", cell: (l) => <><bdi>{l.itemName}</bdi>{l.batchNo ? <Text variant="meta">{t("batchLine", { batch: l.batchNo, expiry: day(l.expiryDate) })}</Text> : null}</> },
          { key: "qty", header: t("qty"), kind: "num", cell: (l) => <bdi dir="ltr">{`${qty(l.qty)} ${l.unitName}`}</bdi> },
          { key: "warehouse", header: t("lineWarehouse"), hidden: !split, cell: (l) => <bdi>{l.warehouseName}</bdi> },
          { key: "price", header: t("price", { currency: cur }), kind: "num", cell: (l) => <bdi dir="ltr">{money(l.unitCost, cur)}</bdi> },
          { key: "discount", header: t("discount"), kind: "num", hidden: !discounted, cell: (l) => (l.discount > 0 ? <bdi dir="ltr">{`${fractionToPercent(l.discount)}%`}</bdi> : "—") },
          { key: "tax", header: t("tax"), kind: "num", hidden: !taxed, cell: (l) => <bdi dir="ltr">{money(l.taxAmount, cur)}</bdi> },
          { key: "total", header: t("lineTotal"), kind: "num", cell: (l) => <bdi dir="ltr">{money(l.lineTotal, cur)}</bdi> },
          { key: "landed", header: later ? tr("costAtPost") : t("landed"), kind: "num", hidden: inv.status !== "posted", cell: (l) => (l.unitCostBase === null ? "—" : <bdi dir="ltr">{money(l.unitCostBase, "SDG")}</bdi>) },
        ]} />
      </Stack>
      {posted && later ? (
        <Stack>
          <Heading>{tr("quantities")}</Heading>
          <DataTable label={tr("quantities")} rows={inv.lines} rowKey={(l) => l.id} rowAttrs={(l) => ({ "data-testid": `prcv-${l.itemCode}` })} columns={[
            { key: "item", header: t("item"), kind: "name", cell: (l) => <bdi>{l.itemName}</bdi> },
            { key: "ordered", header: tr("ordered"), kind: "num", cell: (l) => <bdi dir="ltr">{`${qty(l.qty)} ${l.unitName}`}</bdi> },
            { key: "arrived", header: tr("arrived"), kind: "num", cell: (l) => <bdi dir="ltr">{l.receipt ? qty(l.receipt.received) : "—"}</bdi> },
            { key: "short", header: tr("short"), kind: "num", hidden: !inv.lines.some((l) => l.receipt?.short), cell: (l) => <bdi dir="ltr">{l.receipt ? qty(l.receipt.short) : "—"}</bdi> },
            { key: "open", header: tr("open"), kind: "num", cell: (l) => <bdi dir="ltr">{l.receipt ? qty(l.receipt.open) : "—"}</bdi> },
          ]} />
          {inv.receipt?.status === "none" ? <Text variant="meta">{tr("noneYet")}</Text> : null}
        </Stack>
      ) : null}
      {claims.length > 0 ? (
        <Stack>
          <Heading>{tc("title")}</Heading>
          <ClaimsTable companyId={companyId} branch={branch} rows={claims} today={today} userId={userId} canAct={can.returns} onInvoice label={tc("title")} items={Object.fromEntries(inv.lines.map((l) => [l.itemId, l.itemName]))} />
        </Stack>
      ) : null}
      <ImportCard companyId={companyId} inv={inv} canEdit={can.post} />
      {later && inv.status !== "draft" ? <DistributionsSection companyId={companyId} branch={branch} rows={distributions} invoiceId={inv.id} userId={userId} canAct={posted && can.post} isImport={!!inv.importOf?.isImport} opens={opens} branchId={inv.branchId} may={may} /> : null}
      {inv.extraCosts.length > 0 ? (
        <Stack>
          <Heading>{t("extras")}</Heading>
          <DataTable label={t("extras")} rows={inv.extraCosts} rowKey={(x) => String(x.lineNo)} columns={[
            { key: "d", header: t("extraDescription"), kind: "name", cell: (x) => x.description ?? "—" },
            { key: "a", header: t("extraAmount"), kind: "num", cell: (x) => <bdi dir="ltr">{money(x.amount, "SDG")}</bdi> },
            { key: "p", header: t("extraPaidBy"), cell: (x) => (x.paidBy === "cash" ? `${t("extraCash")} · ${box(x.cashAccountId)}` : t("extraSupplier")) },
          ]} />
        </Stack>
      ) : null}
      {inv.payments.length > 0 ? (
        <Stack>
          <Heading>{t("payment")}</Heading>
          <DataTable label={t("payment")} rows={inv.payments} rowKey={(p) => String(p.lineNo)} columns={[
            { key: "box", header: t("box"), kind: "name", cell: (p) => box(p.cashAccountId) },
            { key: "amount", header: t("payAmount", { currency: cur }), kind: "num", cell: (p) => <bdi dir="ltr">{money(p.amount, p.currency)}</bdi> },
            { key: "ref", header: t("reference"), cell: (p) => (p.reference ? <bdi dir="ltr">{p.reference}</bdi> : "") },
          ]} />
        </Stack>
      ) : null}
      {inv.notes ? <Text variant="meta">{inv.notes}</Text> : null}
      {attachments ? <DocumentAttachments companyId={companyId} docType="purchase_invoice" docId={inv.id} files={attachments.files} canAdd={attachments.add} canRemove={attachments.remove} /> : null}
      <Actions>
        {waits && can.receive ? <Button variant="primary" icon="truck" href={hrefWithBranch(receiveHref(companyId, inv.id), branch)}>{tr("receive")}</Button> : null}
        {posted && later ? <Button icon="chart" href={hrefWithBranch(`/${companyId}/purchases/invoices/${inv.id}/cost`, branch)}>{tk("title")}</Button> : null}
        {inv.status === "draft" && can.post ? <Button icon="receipt" href={hrefWithBranch(`/${companyId}/purchases/invoices/new?draft=${inv.id}`, branch)}>{t("editDraft")}</Button> : null}
        {posted && can.returns && (!later || inv.lines.some((l) => (l.receipt?.received ?? 0) > 0)) ? <Button icon="swap" href={hrefWithBranch(`/${companyId}/purchases/returns/new?invoice=${inv.id}`, branch)}>{t("returnGoods")}</Button> : null}
        {posted && can.returns ? <Button icon="percent" href={hrefWithBranch(`/${companyId}/purchases/returns/new?invoice=${inv.id}&kind=price_credit`, branch)}>{t("creditNote")}</Button> : null}
        {posted && later && can.returns ? <CloseRestButton companyId={companyId} userId={userId} known={Object.fromEntries(claims.map((c) => [c.requests[0], c.number]))} invoice={{ id: inv.id, currency: cur, ...(inv.importOf?.isImport ? { importOf: { rate: String(inv.exchangeRate ?? 0), cif: inv.importOf.incoterm === "CIF", credit: claimBasis?.credit ?? null, kept: claimBasis?.kept ?? true } } : {}) }}
          lines={inv.lines.filter((l) => (l.receipt?.open ?? 0) > 0).map((l) => ({ lineId: l.id, itemName: l.itemName, unitId: l.unitId, unitName: l.unitName, open: l.receipt!.open, ...claimBasis?.lines[l.id] }))} /> : null}
        {/* paid from a box of the invoice's own branch; the shell stays where the person is */}
        {inv.status === "posted" && can.pay && Number(open ?? inv.balanceDue) > 0 ? <Button icon="cash" href={hrefWithBranch(`/${companyId}/purchases/payments/new?supplier=${inv.supplierId}&${AT_PARAM}=${inv.branchId}&${DEBT_PARAM}=${inv.id}`, branch)}>{t("pay")}</Button> : null}
      </Actions>
      <InvoiceDocActions companyId={companyId} number={inv.number} invoiceId={inv.id} status={inv.status} later={later} distributed={(distributions ?? []).filter((d) => d.status === "posted").map((d) => d.number)} supplierId={inv.supplierId} canPost={can.post} canCancel={can.cancel}
        canPrices={can.prices} canItems={can.items} names={inv.lines.map((l) => [`${l.itemId}:${l.unitId}`, `${l.itemName} — ${l.unitName}`])} usdRate={usdRate} />
    </Stack>
      </NoPrint>
      {/* unified printing: the supplier's invoice as it was received and recorded. Not on it: the stock cost per unit (the screen's last column),
          the company's own cost and no part of the supplier's document */}
      <PrintDocument
        {...letterhead}
        title={tp("kind.purchaseInvoice")}
        number={inv.number ?? undefined}
        data={{ title: tp("box.invoice"), rows: [
          { term: t("invoiceDate"), value: <bdi dir="ltr">{day(inv.invoiceDate ?? inv.createdAt)}</bdi> },
          ...(due.date ? [{ term: t("dueDate"), value: <><bdi dir="ltr">{day(due.date)}</bdi>{due.auto ? ` (${t("dueAutoTag")})` : ""}</> }] : []),
          ...(inv.supplierInvoiceNo ? [{ term: t("supplierInvoiceNo"), value: <bdi dir="ltr">{inv.supplierInvoiceNo}</bdi> }] : []),
          ...(inv.supplierInvoiceDate ? [{ term: t("supplierInvoiceDate"), value: <bdi dir="ltr">{day(inv.supplierInvoiceDate)}</bdi> }] : []),
          ...(inv.orderNumber ? [{ term: t("order"), value: <bdi dir="ltr">{inv.orderNumber}</bdi> }] : []),
          { term: tp("currency"), value: <bdi dir="ltr">{paperCurrency(cur, en)}</bdi> },
          ...(cur === "USD" && inv.exchangeRate ? [{ term: t("rateUsed"), value: <bdi dir="ltr">{String(inv.exchangeRate)}</bdi> }] : []),
          { term: t("warehouse"), value: <bdi>{warehouse}</bdi> },
        ] }}
        party={{ title: tp("box.supplier"), rows: partyRows(t("supplier"), { ...inv.partyIdentity, name: inv.supplierName }, letterhead.labels) }}
        status={{ label: ts(inv.status), tone: inv.status === "posted" ? "ok" : inv.status === "draft" ? "draft" : "void" }}
        notice={inv.status === "cancelled" ? t("cancelledNotice", { reason: inv.cancelReason ?? "" }) : null}
        totals={[
          { term: t("subtotal"), value: <bdi dir="ltr">{pm(inv.subtotal, cur)}</bdi> },
          ...(inv.discountTotal ? [{ term: t("discountTotal"), value: <bdi dir="ltr">{pm(inv.discountTotal, cur)}</bdi> }] : []),
          ...(inv.taxTotal ? [{ term: t("taxTotal"), value: <bdi dir="ltr">{pm(inv.taxTotal, cur)}</bdi> }] : []),
          { term: t("total"), value: <bdi dir="ltr">{pm(inv.total, cur)}</bdi>, grand: true },
          // a dollar invoice: what the books recorded it at
          ...(cur === "USD" && inv.totalBase !== null ? [{ term: tp("totalInSdg"), value: <bdi dir="ltr">{pm(inv.totalBase, "SDG")}</bdi> }] : []),
          ...(inv.paidAmount ? [{ term: posted ? t("paidAtPost") : t("paid"), value: <bdi dir="ltr">{pm(inv.paidAmount, cur)}</bdi>, testId: "print-paid" }] : []),
          ...(inv.supplierExtraAmount ? [{ term: t("supplierExtras"), value: <bdi dir="ltr">{pm(inv.supplierExtraAmount, cur)}</bdi> }] : []),
          ...(settled > BigInt(0) ? [{ term: t("settledSince"), value: <bdi dir="ltr">{pm(unitsToFixed(settled, 2), cur)}</bdi>, testId: "print-settled" }] : []),
          // the figure the payables aging and the supplier's statement give; without it the paper says what was paid at the post and no more
          ...(open !== null ? [{ term: t("owedNow"), value: <bdi dir="ltr">{pm(open, cur)}</bdi>, testId: "print-owed" }]
            : owed.state === "unknown" ? [{ term: t("owedNow"), value: t("owedFailed"), testId: "print-owed" }] : []),
          // the extra costs are in pounds and outside the invoice's total (they enter the cost of its items)
          ...(inv.extraCostsTotal ? [{ term: t("extras"), value: <bdi dir="ltr">{pm(inv.extraCostsTotal, "SDG")}</bdi> }] : []),
        ]}
        words={words}
        notes={[
          ...(inv.notes ? [{ label: t("notes"), value: <bdi>{inv.notes}</bdi> }] : []),
          ...(returnElsewhere ? [{ label: tp("notes"), value: t("returnElsewhere") }] : []),
        ]}
        after={inv.extraCosts.length + inv.payments.length === 0 ? null : (
          <>
            {inv.extraCosts.length > 0 ? (
              <>
                <PrintHeading>{t("extras")}</PrintHeading>
                <PrintTable label={t("extras")} rows={inv.extraCosts} rowKey={(x) => String(x.lineNo)} columns={[
                  { key: "d", header: t("extraDescription"), cell: (x) => (x.description ? <bdi>{x.description}</bdi> : "—") },
                  { key: "p", header: t("extraPaidBy"), cell: (x) => (x.paidBy === "cash" ? <>{t("extraCash")} · <bdi>{box(x.cashAccountId)}</bdi></> : t("extraSupplier")) },
                  { key: "a", header: t("extraAmount"), num: true, cell: (x) => <bdi dir="ltr">{pm(x.amount, "SDG")}</bdi> },
                ]} />
              </>
            ) : null}
            {inv.payments.length > 0 ? (
              <>
                <PrintHeading>{t("payment")}</PrintHeading>
                <PrintTable label={t("payment")} rows={inv.payments} rowKey={(p) => String(p.lineNo)} columns={[
                  { key: "box", header: t("box"), cell: (p) => <bdi>{box(p.cashAccountId)}</bdi> },
                  { key: "ref", header: t("reference"), hidden: inv.payments.every((p) => !p.reference), cell: (p) => (p.reference ? <bdi dir="ltr">{p.reference}</bdi> : "—") },
                  { key: "amount", header: t("payAmount", { currency: paperCurrency(cur, en) }), num: true, cell: (p) => <bdi dir="ltr">{pm(p.amount, p.currency)}</bdi> },
                ]} />
              </>
            ) : null}
          </>
        )}
        signatures={[tp("sign.preparedBy"), tp("sign.approvedBy")]}
        footer={letterhead.footer}
      >
        {(close) => (
          <PrintTable close={close} label={t("items")} rows={inv.lines} rowKey={(l) => l.id} numbered columns={[
            { key: "item", header: t("item"), cell: (l) => <><bdi>{l.itemName}</bdi>{l.batchNo ? <> · {t("batchLine", { batch: l.batchNo, expiry: day(l.expiryDate) })}</> : null}</> },
            { key: "qty", header: t("qty"), num: true, cell: (l) => <bdi dir="ltr">{`${qty(l.qty)} ${l.unitName}`}</bdi> },
            { key: "warehouse", header: t("lineWarehouse"), hidden: !split, cell: (l) => <bdi>{l.warehouseName}</bdi> },
            { key: "price", header: t("price", { currency: paperCurrency(cur, en) }), num: true, cell: (l) => <bdi dir="ltr">{pm(l.unitCost, cur)}</bdi> },
            { key: "discount", header: t("discount"), num: true, hidden: !discounted, cell: (l) => (l.discount > 0 ? <bdi dir="ltr">{`${fractionToPercent(l.discount)}%`}</bdi> : "—") },
            { key: "tax", header: t("tax"), num: true, hidden: !taxed, cell: (l) => <bdi dir="ltr">{pm(l.taxAmount, cur)}</bdi> },
            { key: "total", header: t("lineTotal"), num: true, cell: (l) => <bdi dir="ltr">{pm(l.lineTotal, cur)}</bdi> },
          ]} />
        )}
      </PrintDocument>
    </Stack>
  );
}

