import { getLocale, getTranslations } from "next-intl/server";
import type { ReactNode } from "react";
import { partyRows } from "@/components/print-letterhead";
import type { Letterhead } from "@/components/print-letterhead";
import { reportScope } from "@/components/print-scope";
import { PrintAction } from "@/components/ui/PrintAction";
import { PrintReportHeader } from "@/components/ui/PrintDocument";
import { paperCurrency } from "@/lib/print/money";
import { Row, Stack } from "@/components/ui/layout";
import { SalesReports } from "@/features/sales/components/SalesReports";
import { StatementView } from "@/features/sales/components/StatementView";
import type { CustomerStatement, SalesSummary } from "@/types/sales";
import { sampleShell } from "../sample";
import type { Variant } from "./office-docs";

/** Unified printing preview (/design/print?doc=<key>): a customer's statement and a sales report, headed on paper as their pages head them. */
const statement: CustomerStatement = {
  customer: { id: "c1", code: "C-0042", name: "مؤسسة الأمل للمقاولات", currency: "SDG" }, from: "2026-10-01", to: "2026-12-21", currency: "SDG", opening_balance: 50000,
  rows: [
    { entry_id: "e1", number: "JV-MAIN-000228", entry_date: "2026-12-21", line_no: 1, source_type: "sales_invoice", description: "فاتورة INV-2026-00412", memo: null, debit: 1900950, credit: 0, balance: 1950950 },
    { entry_id: "e2", number: "JV-MAIN-000229", entry_date: "2026-12-21", line_no: 2, source_type: "voucher", description: "سند قبض RV-2026-00188", memo: null, debit: 0, credit: 550000, balance: 1400950 },
  ],
  totals: { debit: 1900950, credit: 550000 }, closing_balance: 1400950, truncated: false, branch_scoped: false,
};
const summary: SalesSummary = {
  from: "2026-12-01", to: "2026-12-21", group_by: "day", truncated: false, totals: { invoices: 210, sales: 18270000, returns: 10925, net: 18259075 },
  rows: Array.from({ length: 21 }, (_, i) => ({ key: `2026-12-${String(i + 1).padStart(2, "0")}`, label: `2026-12-${String(i + 1).padStart(2, "0")}`, invoices: 10, sales: 870000, returns: i === 20 ? 10925 : 0, net: i === 20 ? 859075 : 870000 })),
};

async function Statement({ letterhead, variant }: { letterhead: Letterhead; variant: Variant }) {
  const [t, ts] = await Promise.all([getTranslations("printDoc"), getTranslations("sales.statement")]);
  const c = statement.customer;
  const lined = variant({ lines: statement.rows }).lines.map((r, i) => ({ ...r, line_no: i + 1 }));
  const scope = await reportScope({ shell: sampleShell, from: statement.from, to: statement.to, period: true,
    extra: [{ term: t("currency"), value: <bdi dir="ltr">{paperCurrency("SDG", (await getLocale()) === "en")}</bdi> }] });
  return (
    <Stack>
      <Row noPrint><PrintAction label={t("print")} paper="a4" running={c.name} /></Row>
      <StatementView st={{ ...statement, rows: lined }} />
      <PrintReportHeader {...letterhead} title={ts("title", { name: c.name })} scope={scope} scopeTitle={t("box.statement")}
        party={{ title: t("box.customer"), rows: partyRows(t("customer"), { ...c, phone: "0912 000 111" }, { ...letterhead.labels, code: t("code") }) }} />
    </Stack>
  );
}

async function Sales({ letterhead }: { letterhead: Letterhead }) {
  const [t, tr] = await Promise.all([getTranslations("printDoc"), getTranslations("sales.reports")]);
  return (
    <Stack>
      <Row noPrint><PrintAction label={t("print")} /></Row>
      <SalesReports base="/design/print" active="day" query="" summary={summary} profit={null} profitAllowed={false} />
      <PrintReportHeader {...letterhead} title={`${tr("title")} — ${tr("group.day")}`} scope={await reportScope({ shell: sampleShell, from: summary.from, to: summary.to })} />
    </Stack>
  );
}

export const reportDocs: Record<string, (letterhead: Letterhead, variant: Variant) => ReactNode> = {
  "customer-statement": (letterhead, variant) => <Statement letterhead={letterhead} variant={variant} />,
  "sales-report": (letterhead) => <Sales letterhead={letterhead} />,
};
