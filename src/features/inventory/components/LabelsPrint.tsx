"use client";

import { useLocale, useTranslations } from "next-intl";
import dynamic from "next/dynamic";
import { useEffect, useState } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { CellInput, NumberInput, Select, TextInput } from "@/components/ui/inputs";
import { FilterBar, PrintPreview, Row, Stack } from "@/components/ui/layout";
import { List, ListItem } from "@/components/ui/List";
import { SrOnly, Text } from "@/components/ui/text";
import { useErrorMessages } from "@/lib/hooks/useErrorMessages";
import { chooseSymbology, labelBarcodeValue } from "@/lib/inventory/barcode-encode";
import { LABEL_LAYOUTS, MAX_LABELS_PER_PRINT, expandLabels, labelsPerPage } from "@/lib/inventory/label-layout";
import type { LookupResult, PriceListRow } from "@/types/inventory";
import type { ActionResult } from "@/lib/actions/result";
import { fmtNum, nameOf } from "./format";
import { fetchLookup } from "./lookup-client";
import type { LabelData } from "@/components/ui/LabelSheet";

// The print view (SVG barcodes, sheet geometry) is loaded when the page opens, not with the app's first load.
const LabelSheet = dynamic(() => import("@/components/ui/LabelSheet"), { ssr: false, loading: () => null });

export type LabelEntry = {
  itemUnitId: string;
  code: string;
  name: string;
  unitName: string;
  barcodes: string[];
  /** The server's price for the chosen list and branch (SDG), as text; null = none. */
  price: string | null;
  qty: string;
};

const entriesOf = (result: LookupResult, locale: string): Omit<LabelEntry, "qty">[] =>
  result.items.flatMap((it) =>
    it.units.map((u) => ({
      itemUnitId: u.itemUnitId, code: it.code, name: nameOf(it, locale), unitName: u.nameAr, barcodes: u.barcodes,
      price: u.price && u.price.amount !== null ? u.price.amount : null,
    })),
  );

/**
 * Barcode labels: pick items and units with a quantity, choose the price list and the layout (A4 sheet or label-printer roll),
 * check the sheet and print. Prices come from the server (item_lookup: the list's price or the branch's, in pounds, with the
 * rate applied for dollar items); the barcode is drawn here from the unit's barcode (EAN-13) or its code (Code 128).
 */
export function LabelsPrint({ companyId, priceLists, branchId, preview }: {
  companyId: string; priceLists: PriceListRow[]; branchId?: string;
  preview?: { entries: LabelEntry[]; layoutId: string; found?: LookupResult };
}) {
  const t = useTranslations("inventory.labels");
  const locale = useLocale();
  const { message } = useErrorMessages();
  const lists = priceLists.filter((l) => l.isActive);
  const [listId, setListId] = useState(lists.find((l) => l.isDefault)?.id ?? lists[0]?.id ?? "");
  const [layoutId, setLayoutId] = useState(preview?.layoutId ?? "a4-3x8");
  const [skip, setSkip] = useState("0");
  const [entries, setEntries] = useState<LabelEntry[]>(preview?.entries ?? []);
  const [query, setQuery] = useState(preview?.found ? "SUG1" : "");
  const [found, setFound] = useState<ActionResult<LookupResult> | undefined>(preview?.found ? { ok: true, data: preview.found, warnings: [] } : undefined);
  const [busy, setBusy] = useState(false);
  const [failed, setFailed] = useState<string | null>(null);

  const layout = LABEL_LAYOUTS[layoutId] ?? LABEL_LAYOUTS["a4-3x8"];

  // the search: one request per pause in typing; an older request is cancelled and its answer never shown
  useEffect(() => {
    const q = query.trim();
    if (q === "" || preview) return;
    const ctl = new AbortController();
    const id = setTimeout(() => {
      fetchLookup(companyId, q, { branchId, listId, signal: ctl.signal }).then(setFound).catch(() => undefined);
    }, 250);
    return () => { clearTimeout(id); ctl.abort(); };
  }, [query, companyId, branchId, listId, preview]);

  function add(e: Omit<LabelEntry, "qty">) {
    setEntries((cur) => (cur.some((x) => x.itemUnitId === e.itemUnitId) ? cur : [...cur, { ...e, qty: "1" }]));
  }

  // another price list: ask the server again for the prices of what is already chosen
  async function changeList(next: string) {
    setListId(next);
    if (preview || entries.length === 0) return;
    setBusy(true);
    setFailed(null);
    try {
      const prices = new Map<string, string | null>();
      for (const code of new Set(entries.map((e) => e.code))) {
        const res = await fetchLookup(companyId, code, { branchId, listId: next });
        if (!res.ok) { setFailed(message(res)); return; }
        for (const e of entriesOf(res.data, locale)) prices.set(e.itemUnitId, e.price);
      }
      setEntries((cur) => cur.map((e) => (prices.has(e.itemUnitId) ? { ...e, price: prices.get(e.itemUnitId) ?? null } : e)));
    } catch {
      setFailed(t("failed"));
    } finally {
      setBusy(false);
    }
  }

  const qtyOf = (e: LabelEntry) => Math.max(0, Math.min(MAX_LABELS_PER_PRINT, Math.floor(Number(e.qty.replace(/[٠-٩]/g, (d) => String("٠١٢٣٤٥٦٧٨٩".indexOf(d)))) || 0)));
  const labels: LabelData[] = expandLabels(entries.map((e) => ({ ...e, qty: qtyOf(e) }))).map((e) => ({
    value: labelBarcodeValue(e), code: e.code, name: e.name, unitName: e.unitName, price: e.price === null ? null : fmtNum(e.price), currency: "SDG",
  }));
  const undrawable = entries.filter((e) => chooseSymbology(labelBarcodeValue(e)) === null);
  const total = labels.length;
  const skipN = Number(skip) || 0;
  const pageCount = Math.ceil((total + (layout.kind === "sheet" ? skipN : 0)) / labelsPerPage(layout));

  return (
    <Stack gap="lg">
      <Card>
        <Stack noPrint>
          <TextInput label={t("search")} type="search" value={query} onChange={(e) => setQuery(e.target.value)} autoComplete="off" dir="auto" />
          {found && !found.ok ? <Alert tone="error">{message(found)}</Alert> : null}
          {found?.ok ? (
            found.data.items.length === 0 ? <Text>{t("none")}</Text> : (
              <List variant="results">
                {entriesOf(found.data, locale).map((e) => (
                  <ListItem key={e.itemUnitId}>
                    <Row>
                      <span>{e.name} — {e.unitName}</span>
                      <Text variant="code">{e.code}</Text>
                      <Button onClick={() => add(e)} disabled={entries.some((x) => x.itemUnitId === e.itemUnitId)}>
                        {t("add")}<SrOnly> {e.name} {e.unitName}</SrOnly>
                      </Button>
                    </Row>
                  </ListItem>
                ))}
              </List>
            )
          ) : null}
        </Stack>
      </Card>

      <Card>
        <Stack noPrint>
          {failed ? <Alert tone="error">{failed}</Alert> : null}
          {entries.length === 0 ? <Text>{t("empty")}</Text> : (
            <DataTable
              rows={entries}
              rowKey={(e) => e.itemUnitId}
              columns={[
                { key: "item", header: t("columns.item"), kind: "name", cell: (e) => <>{e.name} <Text variant="code">{e.code}</Text></> },
                { key: "unit", header: t("columns.unit"), cell: (e) => e.unitName },
                { key: "price", header: t("columns.price"), cell: (e) => (e.price === null ? t("noPrice") : <bdi dir="ltr">{fmtNum(e.price)} SDG</bdi>) },
                {
                  key: "qty", header: t("qty"),
                  cell: (e) => (
                    <CellInput label={`${t("qty")} — ${e.name} ${e.unitName}`} inputMode="numeric" value={e.qty}
                      onChange={(ev) => setEntries((cur) => cur.map((x) => (x.itemUnitId === e.itemUnitId ? { ...x, qty: ev.target.value } : x)))} />
                  ),
                },
                {
                  key: "remove", header: t("remove"), kind: "actions",
                  cell: (e) => (
                    <Button variant="ghost" onClick={() => setEntries((cur) => cur.filter((x) => x.itemUnitId !== e.itemUnitId))}>
                      {t("remove")}<SrOnly> {e.name} {e.unitName}</SrOnly>
                    </Button>
                  ),
                },
              ]}
            />
          )}
          {undrawable.length > 0 ? <Alert tone="warning">{t("undrawable", { items: undrawable.map((e) => e.name).join("، ") })}</Alert> : null}
          <FilterBar>
            <Select label={t("priceList")} value={listId} onChange={(e) => changeList(e.target.value)} disabled={busy}
              options={lists.map((l) => ({ value: l.id, label: nameOf(l, locale) }))} />
            <Select label={t("layout")} value={layoutId} onChange={(e) => setLayoutId(e.target.value)}
              options={Object.values(LABEL_LAYOUTS).map((l) => ({ value: l.id, label: t(`layouts.${l.id}`) }))} />
            {layout.kind === "sheet" ? (
              <NumberInput integer label={t("skip")} value={skip} onChange={(e) => setSkip(e.target.value)} hint={t("skipHint", { max: labelsPerPage(layout) - 1 })} />
            ) : null}
          </FilterBar>
          <Text testId="label-summary">{t("summary", { labels: total, pages: pageCount })}</Text>
          {total >= MAX_LABELS_PER_PRINT ? <Alert tone="info">{t("capped", { max: MAX_LABELS_PER_PRINT })}</Alert> : null}
          <Row>
            <Button variant="primary" onClick={() => window.print()} disabled={total === 0}>{t("print")}</Button>
          </Row>
        </Stack>
      </Card>

      {total > 0 ? (
        <PrintPreview>
          <LabelSheet layout={layout} labels={labels} skip={layout.kind === "sheet" ? skipN : 0} />
        </PrintPreview>
      ) : null}
    </Stack>
  );
}
