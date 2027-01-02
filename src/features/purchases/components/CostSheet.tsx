// «تكلفة الشحنة» (T013 PR 5b): what one shipment cost, drawn by the server. Every figure is cost and the whole page is internal: its paper says so, and nothing of it stands on a paper for the
// supplier (the invoice's own print is another page's). Its words are in the server-only namespace inventoryCost.
import { getLocale, getTranslations } from "next-intl/server";
import { Button } from "@/components/ui/Button";
import { DataTable } from "@/components/ui/DataTable";
import { DownloadLink } from "@/components/ui/DownloadLink";
import { FactGrid } from "@/components/ui/FactGrid";
import { Actions, NoPrint, Stack } from "@/components/ui/layout";
import { Link } from "@/components/ui/Link";
import { PrintAction } from "@/components/ui/PrintAction";
import { PrintDocument, PrintHeading, PrintTable } from "@/components/ui/PrintDocument";
import type { Letterhead } from "@/components/print-letterhead";
import { Heading, PageHeader, Text } from "@/components/ui/text";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import { moneyOn, paperCurrency } from "@/lib/print/money";
import type { CostLine, ImportCosts } from "@/types/import-costs";
import { expensesOf, footOf, kindLabel } from "../cost-sheet";
import { day, qty } from "./format";

export async function CostSheet({ companyId, branch, costs, letterhead, unallocated }: {
  companyId: string; /** the shell's current branch, kept by the links (R42) */ branch: string | null; costs: ImportCosts; letterhead: Letterhead; /** may open «مصاريف استيراد غير موزعة» */ unallocated: boolean;
}) {
  const [t, ti, tm, tp, te, locale] = await Promise.all([getTranslations("inventoryCost.shipment"), getTranslations("purchases.invoice"), getTranslations("purchases.import4a"), getTranslations("printDoc"), getTranslations("exports"), getLocale()]);
  const en = locale === "en", pm = moneyOn(en), { invoice: inv, sums } = costs;
  const names = new Map(costs.kinds.map((k) => [k.accountId, k.name ? kindLabel(k.name, en) : t("otherBranch")]));
  const m = (v: number | string, testId?: string) => <bdi dir="ltr" data-testid={testId}>{pm(v)}</bdi>;
  const pct = (v: number | null) => (v === null ? "—" : <bdi dir="ltr">{`${v.toFixed(2)}%`}</bdi>);
  const itemName = (l: CostLine) => (en && l.nameEn ? l.nameEn : l.nameAr);
  const received = t(`states.${inv.receiptStatus !== "done" ? inv.receiptStatus : costs.lines.every((l) => l.received === 0) ? "closed" : costs.lines.some((l) => l.short > 0) ? "short" : "done"}`);
  // under an item: its shares, kind by kind, then what moved to it or left it
  const parts = (l: CostLine): [string, number][] => [...(l.extra ? [[t("extra"), l.extra] as [string, number]] : []), ...l.shares.map((s): [string, number] => [names.get(s.accountId) ?? t("otherBranch"), s.amount]),
    ...([[t("fromLost"), l.fromLost], [t("claimed"), l.claimed], [t("credit"), l.credit], [t("left"), l.left]] as [string, number][]).filter(([, v]) => v !== 0)];
  const under = (l: CostLine) => parts(l).map(([k, v], i) => <span key={i}>{i > 0 ? " · " : ""}{k} {m(v)}</span>);
  const sources = [{ key: "goods", label: t("goods"), amount: sums.goods, pct: null as number | null }, ...(sums.extra ? [{ key: "extra", label: t("extra"), amount: sums.extra, pct: null }] : []),
    ...costs.kinds.map((k) => ({ key: k.accountId ?? "hidden", label: names.get(k.accountId)!, amount: k.amount, pct: k.pct }))];
  const foot = footOf(sums);
  const terms = [
    { term: ti("supplier"), value: <bdi>{inv.supplier.name}</bdi> }, { term: ti("invoiceDate"), value: <bdi dir="ltr">{day(inv.date)}</bdi> },
    { term: tp("currency"), value: <bdi dir="ltr">{paperCurrency(inv.currency, en)}</bdi> }, ...(inv.currency === "USD" ? [{ term: t("rate"), value: <bdi dir="ltr">{String(inv.exchangeRate)}</bdi> }] : []),
    ...(inv.isImport ? [{ term: tm("incoterm"), value: inv.incoterm ?? tm("none") }] : []), { term: t("state"), value: received },
  ];
  return (
    <Stack gap="lg">
      <NoPrint>
        <Stack gap="lg">
          <PageHeader eyebrow={t("eyebrow")} title={t("of", { number: inv.number })} intro={t("internal")} actions={<><PrintAction label={tp("print")} paper="a4" scope="document" running={`${t("internal")} · ${inv.number}`} />
            <DownloadLink variant="button" href={`/api/purchases/export/import-costs?company=${companyId}&invoice=${inv.id}`}>{te("download")}</DownloadLink></>} />
          <FactGrid columns={3} items={[
            { label: t("eyebrow"), icon: "receipt", value: <Link href={hrefWithBranch(`/${companyId}/purchases/invoices/${inv.id}`, branch)}><bdi dir="ltr">{inv.number}</bdi></Link>, hint: <bdi dir="ltr">{pm(inv.total, inv.currency)}</bdi> },
            { label: ti("supplier"), icon: "user", value: <Link href={hrefWithBranch(`/${companyId}/purchases/suppliers/${inv.supplier.id}`, branch)}><bdi>{inv.supplier.name}</bdi></Link> },
            { label: ti("invoiceDate"), icon: "calendar", value: <bdi dir="ltr">{day(inv.date)}</bdi> },
            ...(inv.currency === "USD" ? [{ label: t("rate"), icon: "swap" as const, value: <bdi dir="ltr">{String(inv.exchangeRate)}</bdi> }] : []),
            ...(inv.isImport ? [{ label: tm("incoterm"), icon: "info" as const, value: inv.incoterm ?? tm("none") }] : []),
            { label: t("state"), icon: "truck", value: received },
          ]} />
          <Stack>
            <Heading>{t("sources")}</Heading>
            <DataTable label={t("sources")} rows={sources} rowKey={(r) => r.key} columns={[
              { key: "source", header: t("source"), kind: "name", cell: (r) => r.label },
              { key: "amount", header: t("amount"), kind: "num", cellTestId: (r) => `cost-from-${r.key}`, cell: (r) => m(r.amount) },
              { key: "pct", header: t("ofGoods"), kind: "num", hidden: costs.kinds.length === 0, cell: (r) => pct(r.pct) },
            ]} footer={{ source: t("total"), amount: m(sums.all, "cost-all") }} />
          </Stack>
          <Stack>
            <Heading>{t("items")}</Heading>
            <DataTable label={t("items")} rows={costs.lines} rowKey={(l) => l.id} rowAttrs={(l) => ({ "data-testid": `cost-${l.code}` })} columns={[
              { key: "item", header: t("item"), kind: "name", cell: (l) => <div><bdi>{itemName(l)}</bdi>{parts(l).length > 0 ? <Text variant="meta">{under(l)}</Text> : null}</div> },
              { key: "qty", header: t("qty"), kind: "num", cell: (l) => (l.kept > 0 ? <bdi dir="ltr">{`${qty(l.kept)} ${l.unit}`}</bdi> : t("nothing")) },
              { key: "buy", header: t("buy"), kind: "num", cell: (l) => m(l.goods) },
              { key: "expenses", header: t("expenses"), kind: "num", cell: (l) => m(expensesOf(l)) },
              { key: "cost", header: t("cost"), kind: "num", cell: (l) => m(l.total) },
              { key: "unit", header: t("unitCost"), kind: "num", cell: (l) => (l.unitCost === null ? "—" : m(l.unitCost)) },
            ]} />
          </Stack>
          <Stack>
            <Heading>{t("where")}</Heading>
            <DataTable label={t("where")} rows={foot} rowKey={(r) => r.key} columns={[
              { key: "what", header: t("where"), kind: "name", cell: (r) => (r.part ? <Text variant="meta">{t(`sum.${r.key}`)}</Text> : t(`sum.${r.key}`)) },
              { key: "amount", header: t("amount"), kind: "num", cellTestId: (r) => `cost-sum-${r.key}`, cell: (r) => (r.part ? <Text variant="meta">{m(r.amount)}</Text> : m(r.amount)) },
            ]} footer={{ what: t("all"), amount: m(sums.all) }} />
          </Stack>
          <Text variant="meta">{t("onlyDistributed")} {unallocated ? <Link href={hrefWithBranch(`/${companyId}/purchases/unallocated`, branch)}>{t("toUnallocated")}</Link> : null}</Text>
          <Text variant="meta">{t("average")}</Text>
          <Actions><Button href={hrefWithBranch(`/${companyId}/purchases/invoices/${inv.id}`, branch)}>{t("eyebrow")}</Button></Actions>
        </Stack>
      </NoPrint>
      {/* an internal paper: no signatures, nobody outside is handed it */}
      <PrintDocument {...letterhead} title={t("paper")} number={inv.number} notice={t("internal")} data={{ title: t("facts"), rows: terms }} testId="cost-paper"
        totals={[...foot.map((r) => ({ term: t(`sum.${r.key}`), value: m(r.amount) })), { term: t("all"), value: m(sums.all), grand: true }]}
        notes={[{ label: null, value: t("onlyDistributed") }, { label: null, value: t("average") }]} footer={letterhead.footer}>
        {(close) => (
          <>
            <PrintHeading>{t("sources")}</PrintHeading>
            <PrintTable label={t("sources")} rows={sources} rowKey={(r) => r.key} columns={[
              { key: "source", header: t("source"), cell: (r) => r.label }, { key: "amount", header: t("amount"), num: true, cell: (r) => m(r.amount) },
              { key: "pct", header: t("ofGoods"), num: true, hidden: costs.kinds.length === 0, cell: (r) => pct(r.pct) },
            ]} foot={{ source: t("total"), amount: m(sums.all) }} />
            <PrintHeading>{t("items")}</PrintHeading>
            <PrintTable close={close} label={t("items")} rows={costs.lines} rowKey={(l) => l.id} numbered columns={[
              { key: "item", header: t("item"), cell: (l) => <><bdi>{itemName(l)}</bdi>{parts(l).length > 0 ? <><br /><small>{under(l)}</small></> : null}</> },
              { key: "qty", header: t("qty"), num: true, cell: (l) => (l.kept > 0 ? <bdi dir="ltr">{`${qty(l.kept)} ${l.unit}`}</bdi> : t("nothing")) },
              { key: "buy", header: t("buy"), num: true, cell: (l) => m(l.goods) }, { key: "expenses", header: t("expenses"), num: true, cell: (l) => m(expensesOf(l)) },
              { key: "cost", header: t("cost"), num: true, cell: (l) => m(l.total) }, { key: "unit", header: t("unitCost"), num: true, cell: (l) => (l.unitCost === null ? "—" : m(l.unitCost)) },
            ]} />
          </>
        )}
      </PrintDocument>
    </Stack>
  );
}
