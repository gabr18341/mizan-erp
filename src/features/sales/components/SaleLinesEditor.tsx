"use client";

import { useLocale, useTranslations } from "next-intl";
import { useEffect, useRef } from "react";
import type { JSX, SetStateAction } from "react";
import { Alert } from "@/components/ui/Alert";
import { FixLink } from "@/components/ui/FixLink";
import { ItemPicker } from "@/components/ui/ItemPicker";
import { LineItemsGrid } from "@/components/ui/LineItemsGrid";
import { CellInput, Select } from "@/components/ui/inputs";
import { useItemSearch } from "@/features/inventory/components/stock/doc-client";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { LookupItem } from "@/types/inventory";
import { inLineUnit } from "@/lib/inventory/deliveries";
import { money, qty as fmtQty } from "./format";
import { useAvailable } from "./use-available";
import { belowMinimum } from "./min-price";
import { addLine, changeUnit, lineProblemKey, pickedLine, saleFigures } from "./sale-lines-model";
import { typedPriceProblem } from "./typed-price";
import type { SaleLine, TaxRef } from "./sale-lines-model";

let seq = 0;
const nextKey = () => `e${++seq}`;

export type SaleLinesEditorProps = {
  companyId: string;
  /** the lines; `onChange` takes the next lines or an updater of them (two fast scans both land: each adds to the latest lines) */
  lines: SaleLine[]; onChange: (lines: SetStateAction<SaleLine[]>) => void;
  currency: "SDG" | "USD"; priceListId: string | null; usdRate: string | null;
  /** the taxes by id, as saleFigures takes them */
  taxes: Record<string, TaxRef>;
  /** the unit price is typed on the line (a quote); false = the list's price, read only (the sale: the post refuses any other price) */
  canOverridePrice: boolean;
  /** null = a quote: no warehouse, no batch column, no stock hint (the sale editor shows neither today: there is nothing to hide yet) */
  warehouseId: string | null;
  /** T012: the warehouses a line may be sold from (those of the document's branch); one or none = no such column. `defaultLabel`: what a line without its own
   *  says, when the document has no warehouse (a quote) */
  lineWarehouses?: { id: string; name: string }[]; defaultWarehouseLabel?: string;
  /** the server's line errors by line key (lineErrorsByKey of salesErrorsOf's `lines`) */
  errors: Record<string, string>;
  disabled?: boolean;
  /** the branch whose items and prices are searched (the warehouse's branch on a sale, the quote's branch on a quote) */
  branchId: string | null;
  /** the search box is cleared when the customer changes: its results were priced from the last customer's list */
  customerId?: string;
  /** the invoice discount, spread over the lines before their tax (the lines' tax and total columns) */
  discount?: string;
  /** the footer's total when it is not the lines' own (the server's, after it computed another one) */
  total?: string;
};

/**
 * The lines of a sale or a quote (Task 7, split out of SaleForm with no change): the item picker (search or scan) with «أضف صنفاً» under an
 * empty search, and the line grid (quantity, price, tax, line total, remove) with each line's problem. The reprice after a customer or
 * currency change stays with the form (it must run even when this part's code has not arrived); this part only shows the lines it gets.
 */
export function SaleLinesEditor({ companyId, lines, onChange, currency, priceListId, usdRate, taxes, canOverridePrice, errors, disabled, branchId, customerId, discount = "", total, warehouseId, lineWarehouses = [], defaultWarehouseLabel = "" }: SaleLinesEditorProps): JSX.Element {
  const t = useTranslations("sales.sale");
  const ui = useUiMessages();
  const pickerInput = useRef<HTMLInputElement>(null);
  const search = useItemSearch(companyId, branchId, priceListId ?? undefined, "sale");
  const l0 = useTranslations("inventory.lookup");
  const locale = useLocale();
  const fmt = (v: string) => money(v, currency);
  const figures = saleFigures(lines, { discount, taxes });
  const low = belowMinimum(lines, figures);
  const several = lineWarehouses.length > 1;
  // T012: what may be sold of each line's item in its warehouse, beside the quantity (a hint: the post judges); a quote has no stock
  const available = useAvailable(companyId, warehouseId === null ? [] : lines.filter((l) => !l.service).map((l) => ({ itemId: l.itemId, warehouseId: l.warehouseId ?? warehouseId })));
  const { setQuery } = search;
  const lastCustomer = useRef(customerId);
  useEffect(() => {
    if (lastCustomer.current === customerId) return;
    lastCustomer.current = customerId;
    setQuery("");
  }, [customerId, setQuery]);

  function pick(item: LookupItem | null) {
    if (!item) return;
    const line = pickedLine(item, { currency, rate: usdRate });
    if (!line) return;
    onChange((ls) => addLine(ls, line, nextKey()));
    search.setQuery("");
  }

  // a typed price is checked here (Task 7 review): a negative or over-precise price is said on its line, before any save
  const priceBad = (l: SaleLine) => canOverridePrice && typedPriceProblem(l.price) !== null;
  const lineProblem = (l: SaleLine, i: number) => {
    const key = priceBad(l) ? "lineProblem.price" : lineProblemKey(figures.problems.line[i + 1], currency);
    return [key ? t(key) : undefined, errors[l.key]].filter(Boolean).join(" · ") || undefined;
  };

  return (
    <>
      <ItemPicker label={t("addItem")} hint={t("pickHint")} query={search.query} onQueryChange={search.setQuery} options={search.options}
        onPick={(o) => pick(search.byId(o.id))} onEnter={(code) => search.enter(code, pick)} loading={search.loading}
        loadingLabel={t("loading")} emptyLabel={t("noItem")} countLabel={ui.pickerCount} inputRef={pickerInput} disabled={disabled}
        emptyBelow />
      {search.query.trim() && !search.loading && search.options.length === 0 ? (
        // an empty catalogue is a dead end without this (final review S4): «أضف صنفاً» (or who can), and back here with the lines kept
        search.notOffered
          ? <Alert tone="warning">{l0("notForSale", { name: locale === "en" && search.notOffered.nameEn ? search.notOffered.nameEn : search.notOffered.nameAr, code: search.notOffered.code })}</Alert>
          : <Alert tone="info" action={<FixLink fix={{ id: "items" }} />}>{t("noItem")}</Alert>
      ) : null}
      <LineItemsGrid
        label={t("linesLabel")}
        rows={lines}
        rowKey={(l) => l.key}
        emptyLabel={t("noLines")}
        onAdd={() => pickerInput.current?.focus()}
        addLabel={t("addItem")}
        onRemove={(l) => onChange((ls) => ls.filter((x) => x.key !== l.key))}
        removeLabel={(l) => t("remove", { item: l.name })}
        removeHeader={t("removeHeader")}
        addedMessage={ui.lineAdded}
        removedMessage={ui.lineRemoved}
        errorSummary={ui.tableErrors}
        rowErrors={lineProblem}
        disabled={disabled}
        columns={[
          { key: "item", header: t("item"), kind: "name", cell: (l) => (l.units && l.units.length > 1 ? (
            <><bdi>{l.name}</bdi>
              <Select label={t("unitOf", { item: l.name })} labelHidden value={l.itemUnitId} disabled={disabled}
                onChange={(e) => onChange((ls) => ls.map((x) => (x.key === l.key ? changeUnit(x, e.target.value) : x)))}
                options={l.units.map((u) => ({ value: u.itemUnitId, label: u.name }))} /></>
          ) : <bdi>{l.name} — {l.unitName}</bdi>) },
          { key: "qty", header: t("qty"), kind: "num", size: "s",
            cell: (l) => <CellInput label={`${t("qty")} ${l.name}`} inputMode="decimal" dir="ltr" value={l.qty} disabled={disabled}
              onChange={(e) => onChange((ls) => ls.map((x) => (x.key === l.key ? { ...x, qty: e.target.value } : x)))} /> },
          { key: "warehouse", header: t("lineWarehouse"), size: "l", hidden: !several, cell: (l) => (l.service ? "—" :
            <Select label={t("warehouseOf", { item: l.name })} labelHidden value={l.warehouseId ?? warehouseId ?? ""} disabled={disabled}
              onChange={(e) => { const w = e.target.value; onChange((ls) => ls.map((x) => (x.key === l.key ? { ...x, warehouseId: w && w !== warehouseId ? w : undefined } : x))); }}
              options={[...(warehouseId === null ? [{ value: "", label: defaultWarehouseLabel }] : []), ...lineWarehouses.map((w) => ({ value: w.id, label: w.name }))]} />
          ) },
          { key: "available", header: t("availableColumn"), kind: "num", hidden: warehouseId === null || available.size === 0, cell: (l) => {
            const a = available.get(`${l.itemId}:${l.warehouseId ?? warehouseId}`);
            return a === undefined ? "—" : <bdi dir="ltr" data-testid="line-available">{fmtQty(l.factor ? inLineUnit(a, l.factor) : a)}</bdi>;
          } },
          { key: "price", header: t("price"), kind: "num", cell: (l) => (canOverridePrice
            ? <CellInput label={`${t("price")} ${l.name}`} inputMode="decimal" dir="ltr" value={l.price ?? ""} disabled={disabled} invalid={priceBad(l)}
                onChange={(e) => onChange((ls) => ls.map((x) => (x.key === l.key ? { ...x, price: e.target.value, priceIssue: null } : x)))} />
            : l.price === null ? "—" : <bdi dir="ltr">{fmt(l.price)}</bdi>) },
          { key: "tax", header: t("tax"), kind: "num", cell: (l) => {
            const f = figures.lines[lines.indexOf(l)];
            return f && f.tax !== "0.00" ? <bdi dir="ltr">{fmt(f.tax)}</bdi> : "—";
          } },
          { key: "total", header: t("lineTotal"), kind: "num", cell: (l) => {
            const f = figures.lines[lines.indexOf(l)];
            return f ? <bdi dir="ltr">{fmt(f.total)}</bdi> : "—";
          } },
        ]}
        totals={{ total: <bdi dir="ltr" data-testid="sale-total">{fmt(total ?? figures.total)}</bdi> }}
      />
      {low.length > 0 ? (
        <Alert tone="warning"><span data-testid="below-min">
          {low.map((x) => t("belowMinLine", { item: x.name, unit: x.unitName, net: fmt(x.net), min: fmt(x.min) })).join(" · ")} {t(warehouseId === null ? "belowMinQuote" : "belowMinNote")}
        </span></Alert>
      ) : null}
    </>
  );
}
