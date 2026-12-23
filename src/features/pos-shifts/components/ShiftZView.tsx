import { getTranslations } from "next-intl/server";
import { Alert } from "@/components/ui/Alert";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { FactGrid } from "@/components/ui/FactGrid";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Stack } from "@/components/ui/layout";
import { Heading, PageHeader, Text } from "@/components/ui/text";
import { fmtWhen } from "@/features/inventory/components/stock/stock-format";
import { money } from "@/features/sales/components/format";
import type { ShiftZ } from "../model";
import { diffTone } from "../model";
import { CloseShiftOnline } from "./CloseShiftOnline";
import { ZPrint } from "./ZPrint";

/**
 * The Z report of a closed shift, or the X report (so far) of an open one (report_shift_z): sales by method, the drawer (opening, in,
 * out, cash refunds, expected, counted), over / short, the cash of documents that arrived after the close (late_cash) and who closed it.
 * Printed on the receipt printer (80 mm) or A4. A supervisor may close an open shift here (O41).
 */
export async function ShiftZView({ companyId, z, terminal, cashier, closedBy, canClose, logoPath }: {
  /** the company's logo, for the printed report */
  logoPath: string | null;
  companyId: string; z: ShiftZ; terminal: string | null; cashier: string; closedBy: string | null; canClose: boolean;
}) {
  const [t, tm, te] = await Promise.all([getTranslations("sales.posShifts"), getTranslations("sales.methods"), getTranslations("sales")]);
  const open = z.status === "open";
  const title = open ? t("xTitle") : t("zTitle");
  const method = (m: { method: string; currency: string }) => (tm.has(m.method) ? tm(m.method) : m.method) + (m.currency === "USD" ? " (USD)" : "");
  const rows = [
    { term: t("z.invoices"), value: String(z.invoices) },
    { term: t("z.total"), value: money(z.total, "SDG") },
    ...z.byMethod.map((m) => ({ term: method(m), value: money(m.amount, m.currency === "USD" ? "USD" : "SDG") })),
    { term: t("z.opening"), value: money(z.opening, "SDG") },
    { term: t("z.cashIn"), value: money(z.cashIn, "SDG") },
    { term: t("z.cashOut"), value: money(z.cashOut, "SDG") },
    { term: t("z.refundCash"), value: money(z.refundCash, "SDG") },
    { term: t("z.expected"), value: money(z.expectedCash, "SDG") },
    { term: t("z.counted"), value: z.countedCash === null ? "—" : money(z.countedCash, "SDG") },
    { term: t("z.grossDifference"), value: z.difference === null ? "—" : money(z.difference, "SDG") },
    { term: t("z.lateCash"), value: money(z.lateCash, "SDG") },
    { term: t("z.overShort"), value: z.netDifference === null ? "—" : money(z.netDifference, "SDG") },
  ];
  const subtitle = [terminal ?? "", t("z.cashierIs", { name: cashier }), `${fmtWhen(z.openedAt)}${z.closedAt ? ` – ${fmtWhen(z.closedAt)}` : ""}`,
    closedBy ? t("z.closedByIs", { name: closedBy }) : ""].filter(Boolean).join(" · ");
  // the headline over / short is the server's net figure (late cash counted: what the books hold), round 1, I5
  const tone = diffTone(z.netDifference);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={te("eyebrow")} title={title} intro={open ? t("xIntro") : undefined}
        actions={<StatusBadge tone={open ? "draft" : "posted"}>{t(`status.${z.status}`)}</StatusBadge>} />
      <FactGrid columns={3} items={[
        { label: t("col.terminal"), icon: "terminal", value: <bdi>{terminal ?? "—"}</bdi> },
        { label: t("col.cashier"), icon: "user", value: <bdi dir="ltr">{cashier}</bdi> },
        { label: t("col.opened"), icon: "calendar", value: <bdi dir="ltr">{fmtWhen(z.openedAt)}</bdi> },
        { label: t("col.closed"), icon: "calendar", value: z.closedAt ? <bdi dir="ltr">{fmtWhen(z.closedAt)}</bdi> : "—" },
        { label: t("col.closedBy"), icon: "user", value: closedBy ? <bdi dir="ltr">{closedBy}</bdi> : "—" },
        { label: t("z.overShort"), icon: "cash", value: z.netDifference === null ? "—" : <bdi dir="ltr" data-testid="shift-over-short">{money(z.netDifference, "SDG")}</bdi>,
          hint: Number(z.lateCash) !== 0 ? t("lateShort", { amount: money(z.lateCash, "SDG") }) : undefined,
          tone: tone === "good" ? "good" : tone ? "warn" : undefined },
      ]} />
      {Number(z.lateCash) !== 0 ? <Alert tone="info">{t("lateHint", { amount: money(z.lateCash, "SDG") })}</Alert> : null}
      <Stack>
        <Heading>{t("z.figures")}</Heading>
        <DataTable label={title} rows={rows.map((r, i) => ({ ...r, i }))} rowKey={(r) => String(r.i)} columns={[
          { key: "term", header: t("z.item"), kind: "name", cell: (r) => r.term },
          { key: "value", header: t("z.value"), kind: "num", cell: (r) => <bdi dir="ltr">{r.value}</bdi> },
        ]} />
        <ZPrint companyId={companyId} logoPath={logoPath} title={title} subtitle={subtitle} rows={rows} />
      </Stack>
      {open ? (
        <Card>
          <Stack>
            <Heading>{t("close.title")}</Heading>
            {canClose ? <CloseShiftOnline companyId={companyId} shiftId={z.shiftId} /> : <Text variant="meta">{t("close.who")}</Text>}
          </Stack>
        </Card>
      ) : null}
    </Stack>
  );
}
