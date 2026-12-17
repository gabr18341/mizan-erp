"use client";

import { useLocale, useTranslations } from "next-intl";
import { useEffect, useRef } from "react";
import { Button } from "@/components/ui/Button";
import { DataTable } from "@/components/ui/DataTable";
import { ItemPicker } from "@/components/ui/ItemPicker";
import { DateInput } from "@/components/ui/DateInput";
import { QuantityInput } from "@/components/ui/QuantityInput";
import { CodeInput, Select, TextInput } from "@/components/ui/inputs";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { Stack } from "@/components/ui/layout";
import { SrOnly, Text } from "@/components/ui/text";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { Ref } from "react";
import type { LookupItem } from "@/types/inventory";
import type { BatchOption } from "@/types/stock";
import { ADJUSTMENT_REASONS } from "@/types/stock";
import { fetchItemCost, fetchItemStock, useItemSearch } from "./doc-client";
import { baseQtyIssue, qtyDecimalsFor } from "./stock-qty";
import type { LineDraft, LineProblem } from "./stock-model";
import { COST_DECIMALS, costColumnShown, entryCost } from "./voucher-cost";
import type { VoucherCostLabels, VoucherLineExtras } from "./voucher-cost";
import type { VoucherDirection } from "@/types/voucher";
import { fmtIsoDate, fmtNum } from "./stock-format";

export type EditorLine = LineDraft & { itemLabel: string; itemCode: string; units: { value: string; label: string }[]; batches: BatchOption[]; isWeighed: boolean; baseUnitId: string | null;
  /** R54: the factors the page knows (unit id -> factor) and the base unit's name, for the client mirror of fraction_base_qty */
  factors?: Record<string, string>; baseUnitName?: string } & VoucherLineExtras;

let seq = 0;
const newKey = () => `l${Date.now().toString(36)}${(seq++).toString(36)}`;

/** A line for a picked item: the unit the barcode named (a carton) or the base unit; batches come from the warehouse. */
export function lineFor(item: LookupItem, locale: string, fractions: Record<string, boolean>): EditorLine {
  const base = item.units.find((u) => u.factor === "1") ?? item.units[0];
  const matched = item.units.find((u) => u.itemUnitId === item.matchedItemUnitId) ?? base;
  return {
    key: newKey(), itemId: item.id, itemLabel: locale === "en" && item.nameEn ? item.nameEn : item.nameAr, itemCode: item.code,
    unitId: matched?.unitId ?? "", units: item.units.map((u) => ({ value: u.unitId, label: u.nameAr })) /* item_lookup names units in Arabic only (minor 9) */, qty: "", batchId: "", trackBatches: false,
    batches: [], isWeighed: item.isWeighed, baseUnitId: base?.unitId ?? null,
    factors: Object.fromEntries(item.units.map((u) => [u.unitId, u.factor])), baseUnitName: base?.nameAr,
    decimals: qtyDecimalsFor({ isWeighed: item.isWeighed, baseUnitId: base?.unitId ?? null }, matched?.unitId ?? "", fractions), note: "", reason: "",
  };
}

/**
 * The lines of a transfer or a write-off: add an item with the picker (scanner-safe), then its unit, quantity (R41a), batch for a
 * tracked item, a line reason (write-offs) and a note. Per-line problems come from the screen (`problems`) or the server (`serverErrors`
 * by line number). No arithmetic: the server converts units.
 */
export function DocLinesEditor({ companyId, branchId, warehouseId, fractions, lines, onChange, problems, serverErrors, withReason, disabled, label, pickerRef, voucher }: {
  companyId: string; branchId: string | null; warehouseId: string; lines: EditorLine[];
  /** O22: unit id -> allows_fractions: a line's quantity box takes 0 or 3 decimals from its unit (and follows a unit change). */
  fractions: Record<string, boolean>;
  /** Always given an update of the CURRENT lines: a late answer (a batch list) must not overwrite lines added meanwhile (I-6). */
  onChange: (update: (lines: EditorLine[]) => EditorLine[]) => void;
  problems: Record<string, LineProblem>; serverErrors: Record<number, string>; withReason?: boolean; disabled?: boolean; label: string;
  /** The item picker's search box: the editor gives it focus again after its own save (the next scan lands there). */
  pickerRef?: Ref<HTMLInputElement>;
  /**
   * Manual stock vouchers (side task SV): an issue may name a batch (none = the oldest expiry first at posting); a receipt of a tracked item
   * types its batch number and expiry date; a receipt shows a unit-cost column ONLY when `costVisible` (inventory.cost.view), prefilled with
   * the item's current average (never read, never rendered otherwise).
   */
  voucher?: { direction: VoucherDirection; costVisible: boolean; /** the cost words, read on the server for a cost holder only (inventoryCost): they never reach other members */ costLabels?: VoucherCostLabels };
}) {
  const tc = useTranslations("inventory.stock.common");
  const tw = useTranslations("inventory.stock.writeOffs");
  const tv = useTranslations("inventory.stock.vouchers");
  const locale = useLocale();
  const ui = useUiMessages();
  const te = useTranslations("errors");
  // R54 at the quantity field: on a whole-only base, the quantity in another unit must be whole once converted (the server decides too)
  const baseError = (l: EditorLine): string | undefined => {
    const issue = baseQtyIssue(l, l.unitId, l.factors?.[l.unitId], l.qty, fractions);
    if (!issue) return undefined;
    return te("field.fraction_base_qty", { qty: l.qty, unit: l.units.find((u) => u.value === l.unitId)?.label ?? "", base_qty: issue.baseQty, base_unit: l.baseUnitName ?? "" });
  };
  const search = useItemSearch(companyId, branchId);

  const update = (key: string, patch: Partial<EditorLine>) => onChange((cur) => cur.map((l) => (l.key === key ? { ...l, ...patch } : l)));

  /** A line's batches in the warehouse, patched into THAT line when they arrive (by key, on the current lines). */
  async function loadBatches(key: string, itemId: string, wh: string) {
    const stock = wh ? await fetchItemStock(companyId, itemId, wh) : null;
    if (!stock) return;
    onChange((cur) => cur.map((l) => (l.key === key ? { ...l, trackBatches: stock.trackBatches, batches: stock.batches,
      batchId: stock.batches.some((b) => b.id === l.batchId) ? l.batchId : "" } : l)));
  }

  const showCost = !!voucher && costColumnShown(voucher.direction, voucher.costVisible);
  /** The item's average cost (per base unit) into THAT line; the cost box starts from it unless a person already typed one. */
  async function loadCost(key: string, itemId: string) {
    const r = await fetchItemCost(companyId, itemId);
    if (!r) return;
    onChange((cur) => cur.map((l) => (l.key === key ? { ...l, avgBase: r.avgBase, ...(l.costTouched ? {} : { unitCost: entryCost(r.avgBase, l.factors?.[l.unitId]) }) } : l)));
  }

  function add(item: LookupItem | null) {
    if (!item) return;
    const line = lineFor(item, locale, fractions);
    onChange((cur) => [...cur, line]);
    void loadBatches(line.key, item.id, warehouseId);
    if (showCost) void loadCost(line.key, item.id);
  }

  // a saved draft's tracked lines know only their own batch: read the warehouse's batches once (with their quantities)
  useEffect(() => {
    for (const l of lines) if (l.trackBatches && l.batches.every((b) => b.qty === null)) void loadBatches(l.key, l.itemId, warehouseId);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  // another warehouse: the tracked lines' batch lists (and their quantities) are read again for it (minor 10)
  const lastWarehouse = useRef(warehouseId);
  useEffect(() => {
    if (lastWarehouse.current === warehouseId) return;
    lastWarehouse.current = warehouseId;
    for (const l of lines) if (l.trackBatches) void loadBatches(l.key, l.itemId, warehouseId);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [warehouseId]);

  const problemText = (l: EditorLine): string | undefined => {
    const p = problems[l.key];
    if (!p) return undefined;
    if (p === "batch" && voucher?.direction === "receipt") return tv("problems.batchNo");
    if (p === "expiry") return tv("problems.expiry");
    if (p === "item" || p === "qty" || p === "batch") return tc(`problems.${p}`);
    return undefined; // a malformed number is shown under its own field (QuantityInput)
  };

  const noteInput = (l: EditorLine) => (
    <TextInput labelHidden label={`${tc("note")} — ${l.itemLabel}`} value={l.note} maxLength={400} onChange={(e) => update(l.key, { note: e.target.value })} disabled={disabled} />
  );
  return (
    <Stack>
      <ItemPicker label={tc("addItem")} hint={tc("pickHint")} query={search.query} onQueryChange={search.setQuery} options={search.options}
        onPick={(o) => { search.setQuery(""); add(search.byId(o.id)); }} onEnter={(q) => search.enter(q, add)} loading={search.loading}
        loadingLabel={tc("searching")} emptyLabel={tc("noItem")} countLabel={ui.pickerCount} disabled={disabled || !branchId} inputRef={pickerRef} />
      {lines.length > 0 ? (
        <DataTable editable label={label} rows={lines} rowKey={(l) => l.key}
          rowError={(l, i) => problemText(l) ?? serverErrors[i + 1]} errorSummary={ui.tableErrors}
          columns={[
            { key: "item", header: tc("item"), kind: "name", cell: (l) => <Stack><Text as="span">{l.itemLabel}</Text><Text variant="code">{l.itemCode}</Text></Stack> },
            {
              // the quantity keeps its box and unit beside it (I-8, R48: the width is on the box, not the cell)
              key: "qty", header: tc("qty"), size: "qty" as const, cell: (l) => (
                <QuantityInput labelHidden label={`${tc("qty")} — ${l.itemLabel}`} value={l.qty} onChange={(v) => update(l.key, { qty: v })} decimals={l.decimals} messages={ui.quantity} error={baseError(l)}
                  units={l.units} unitValue={l.unitId} onUnitChange={(u) => update(l.key, { unitId: u, decimals: qtyDecimalsFor(l, u, fractions), ...(showCost && !l.costTouched && l.avgBase !== undefined ? { unitCost: entryCost(l.avgBase, l.factors?.[u]) } : {}) })} unitLabel={`${tc("unit")} — ${l.itemLabel}`} disabled={disabled} />
              ),
            },
            ...(showCost ? [{
              // the cost per entered unit, from the item's current average until a person types one (only a cost holder has this column)
              key: "cost", header: voucher?.costLabels?.unitCost ?? "", size: "l" as const, cell: (l: EditorLine) => (
                <QuantityInput labelHidden label={`${voucher?.costLabels?.unitCost ?? ""} — ${l.itemLabel}`} value={l.unitCost ?? ""} onChange={(v) => update(l.key, { unitCost: v, costTouched: true })} decimals={COST_DECIMALS} messages={ui.quantity}
                  hint={l.avgBase === null && (l.unitCost ?? "") === "" ? voucher?.costLabels?.unknown : l.costTouched ? undefined : l.avgBase ? voucher?.costLabels?.average : undefined} disabled={disabled} />
              ),
            }] : []),
            {
              key: "batch", header: voucher?.direction === "receipt" ? tv("batchAndExpiry") : tc("batch"), size: voucher?.direction === "receipt" ? "date" as const : "xl" as const, cell: (l) => voucher?.direction === "receipt" ? (l.trackBatches ? (
                <Stack>
                  <CodeInput labelHidden label={`${tv("batchNo")} — ${l.itemLabel}`} placeholder={tv("batchNo")} value={l.batchNo ?? ""} maxLength={60} onChange={(e) => update(l.key, { batchNo: e.target.value })} disabled={disabled} />
                  <DateInput labelHidden label={`${tv("expiry")} — ${l.itemLabel}`} value={l.expiryDate ?? ""} onChange={(v) => update(l.key, { expiryDate: v })} messages={ui.date} disabled={disabled} />
                </Stack>
              ) : <Text variant="meta" as="span">—</Text>) : l.trackBatches ? (
                // a voucher may leave the batch to the server: «تلقائي» stays its first choice, as in the plain select
                <SearchSelect compact labelHidden label={`${tc("batch")} — ${l.itemLabel}`} messages={ui.select} value={l.batchId} onChange={(v) => update(l.key, { batchId: v })}
                  disabled={disabled} placeholder={voucher ? tv("autoBatch") : tc("chooseBatch")}
                  options={[...(voucher ? [{ value: "", label: tv("autoBatch") }] : []), ...l.batches.map((b) => ({
                    value: b.id,
                    label: `${b.qty === null ? b.batchNo : tc("batchQty", { batch: b.batchNo, qty: fmtNum(b.qty) })}${b.expiryDate ? ` · ${tc("batchExpiry", { date: fmtIsoDate(b.expiryDate) })}` : ""}`,
                  }))]} />
              ) : <Text variant="meta" as="span">—</Text>,
            },
            // a write-off line stacks its reason over its note in one column, so the batch keeps room at 1280 (I-8)
            withReason ? {
              key: "reasonNote", header: tw("reasonAndNote"), size: "l" as const, cell: (l: EditorLine) => (
                <Stack>
                  <Select labelHidden label={`${tw("lineReason")} — ${l.itemLabel}`} value={l.reason} onChange={(e) => update(l.key, { reason: e.target.value })} disabled={disabled}
                    options={[{ value: "", label: tw("sameAsDoc") }, ...ADJUSTMENT_REASONS.map((r) => ({ value: r, label: tw(`reasons.${r}`) }))]} />
                  {noteInput(l)}
                </Stack>
              ),
            } : { key: "note", header: tc("note"), size: "l" as const, cell: (l: EditorLine) => noteInput(l) },
            {
              key: "remove", header: tc("remove"), kind: "actions", cell: (l) => (
                <Button variant="ghost" disabled={disabled} onClick={() => onChange((cur) => cur.filter((x) => x.key !== l.key))}>×<SrOnly>{tc("removeLine", { item: l.itemLabel })}</SrOnly></Button>
              ),
            },
          ]} />
      ) : null}
      <Text variant="meta">{tc("lineCount", { count: lines.length })}</Text>
    </Stack>
  );
}
