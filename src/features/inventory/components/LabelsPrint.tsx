"use client";

import { useLocale, useTranslations } from "next-intl";
import dynamic from "next/dynamic";
import { useEffect, useState } from "react";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Field } from "@/components/ui/Field";
import { useErrorMessages } from "@/lib/hooks/useErrorMessages";
import { chooseSymbology, labelBarcodeValue } from "@/lib/inventory/barcode-encode";
import { LABEL_LAYOUTS, MAX_LABELS_PER_PRINT, expandLabels, labelsPerPage } from "@/lib/inventory/label-layout";
import type { LookupResult, PriceListRow } from "@/types/inventory";
import type { ActionResult } from "@/lib/actions/result";
import { fmtNum, nameOf } from "./format";
import { fetchLookup } from "./lookup-client";
import type { LabelData } from "./LabelSheet";

// The print view (SVG barcodes, sheet geometry) is loaded when the page opens, not with the app's first load.
const LabelSheet = dynamic(() => import("./LabelSheet"), { ssr: false, loading: () => null });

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
    <div className="mz-stack mz-stack--lg">
      <Card>
        <div className="mz-stack mz-no-print">
          <Field label={t("search")} type="search" value={query} onChange={(e) => setQuery(e.target.value)} autoComplete="off" dir="auto" />
          {found && !found.ok ? <Banner tone="error">{message(found)}</Banner> : null}
          {found?.ok ? (
            found.data.items.length === 0 ? <p className="mz-body">{t("none")}</p> : (
              <ul className="mz-results">
                {entriesOf(found.data, locale).map((e) => (
                  <li key={e.itemUnitId}>
                    <div className="mz-row">
                      <span>{e.name} — {e.unitName}</span>
                      <span className="mz-code">{e.code}</span>
                      <Button onClick={() => add(e)} disabled={entries.some((x) => x.itemUnitId === e.itemUnitId)}>
                        {t("add")}<span className="mz-sr"> {e.name} {e.unitName}</span>
                      </Button>
                    </div>
                  </li>
                ))}
              </ul>
            )
          ) : null}
        </div>
      </Card>

      <Card>
        <div className="mz-stack mz-no-print">
          {failed ? <Banner tone="error">{failed}</Banner> : null}
          {entries.length === 0 ? <p className="mz-body">{t("empty")}</p> : (
            <div className="mz-table-wrap">
              <table className="mz-table mz-table--dense mz-table--cards">
                <thead>
                  <tr>
                    <th scope="col">{t("columns.item")}</th>
                    <th scope="col">{t("columns.unit")}</th>
                    <th scope="col">{t("columns.price")}</th>
                    <th scope="col">{t("qty")}</th>
                    <th scope="col"><span className="mz-sr">{t("remove")}</span></th>
                  </tr>
                </thead>
                <tbody>
                  {entries.map((e) => (
                    <tr key={e.itemUnitId}>
                      <td className="mz-col-name">{e.name} <span className="mz-code">{e.code}</span></td>
                      <td data-label={t("columns.unit")}>{e.unitName}</td>
                      <td data-label={t("columns.price")}>{e.price === null ? t("noPrice") : <bdi dir="ltr">{fmtNum(e.price)} SDG</bdi>}</td>
                      <td data-label={t("qty")}>
                        <input className="mz-field__input mz-price-input" dir="ltr" inputMode="numeric" aria-label={`${t("qty")} — ${e.name} ${e.unitName}`}
                          value={e.qty} onChange={(ev) => setEntries((cur) => cur.map((x) => (x.itemUnitId === e.itemUnitId ? { ...x, qty: ev.target.value } : x)))} />
                      </td>
                      <td>
                        <Button variant="ghost" onClick={() => setEntries((cur) => cur.filter((x) => x.itemUnitId !== e.itemUnitId))}>
                          {t("remove")}<span className="mz-sr"> {e.name} {e.unitName}</span>
                        </Button>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
          {undrawable.length > 0 ? <Banner tone="warn">{t("undrawable", { items: undrawable.map((e) => e.name).join("، ") })}</Banner> : null}
          <div className="mz-filters">
            <Field as="select" label={t("priceList")} value={listId} onChange={(e) => changeList(e.target.value)} disabled={busy}>
              {lists.map((l) => <option key={l.id} value={l.id}>{nameOf(l, locale)}</option>)}
            </Field>
            <Field as="select" label={t("layout")} value={layoutId} onChange={(e) => setLayoutId(e.target.value)}>
              {Object.values(LABEL_LAYOUTS).map((l) => <option key={l.id} value={l.id}>{t(`layouts.${l.id}`)}</option>)}
            </Field>
            {layout.kind === "sheet" ? (
              <Field label={t("skip")} value={skip} onChange={(e) => setSkip(e.target.value)} inputMode="numeric" dir="ltr" hint={t("skipHint", { max: labelsPerPage(layout) - 1 })} />
            ) : null}
          </div>
          <p className="mz-body" data-testid="label-summary">{t("summary", { labels: total, pages: pageCount })}</p>
          {total >= MAX_LABELS_PER_PRINT ? <Banner tone="info">{t("capped", { max: MAX_LABELS_PER_PRINT })}</Banner> : null}
          <div className="mz-row">
            <Button variant="primary" onClick={() => window.print()} disabled={total === 0}>{t("print")}</Button>
          </div>
        </div>
      </Card>

      {total > 0 ? (
        <div className="mz-label-preview">
          <LabelSheet layout={layout} labels={labels} skip={layout.kind === "sheet" ? skipN : 0} />
        </div>
      ) : null}
    </div>
  );
}
