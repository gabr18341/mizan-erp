"use client";

import { useLocale, useTranslations } from "next-intl";
import { Button } from "@/components/ui/Button";
import { DataTable } from "@/components/ui/DataTable";
import { ItemPicker } from "@/components/ui/ItemPicker";
import { QuantityInput } from "@/components/ui/QuantityInput";
import { Select, TextInput } from "@/components/ui/inputs";
import { Stack } from "@/components/ui/layout";
import { SrOnly, Text } from "@/components/ui/text";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { LookupItem } from "@/types/inventory";
import type { BatchOption } from "@/types/stock";
import { ADJUSTMENT_REASONS } from "@/types/stock";
import { fetchItemStock, useItemSearch } from "./doc-client";
import { qtyDecimals } from "./stock-model";
import type { LineDraft, LineProblem } from "./stock-model";
import { fmtIsoDate, fmtNum } from "./stock-format";

export type EditorLine = LineDraft & { itemLabel: string; itemCode: string; units: { value: string; label: string }[]; batches: BatchOption[] };

let seq = 0;
const newKey = () => `l${Date.now().toString(36)}${(seq++).toString(36)}`;

/** A line for a picked item: the unit the barcode named (a carton) or the base unit; batches come from the warehouse. */
export function lineFor(item: LookupItem, locale: string): EditorLine {
  const base = item.units.find((u) => u.factor === "1") ?? item.units[0];
  const matched = item.units.find((u) => u.itemUnitId === item.matchedItemUnitId) ?? base;
  return {
    key: newKey(), itemId: item.id, itemLabel: locale === "en" && item.nameEn ? item.nameEn : item.nameAr, itemCode: item.code,
    unitId: matched?.unitId ?? "", units: item.units.map((u) => ({ value: u.unitId, label: u.nameAr })), qty: "", batchId: "", trackBatches: false,
    batches: [], decimals: qtyDecimals(item), note: "", reason: "",
  };
}

/**
 * The lines of a transfer or a write-off: add an item with the picker (scanner-safe), then its unit, quantity (R41a), batch for a
 * tracked item, a line reason (write-offs) and a note. Per-line problems come from the screen (`problems`) or the server (`serverErrors`
 * by line number). No arithmetic: the server converts units.
 */
export function DocLinesEditor({ companyId, branchId, warehouseId, lines, onChange, problems, serverErrors, withReason, disabled, label }: {
  companyId: string; branchId: string | null; warehouseId: string; lines: EditorLine[]; onChange: (lines: EditorLine[]) => void;
  problems: Record<string, LineProblem>; serverErrors: Record<number, string>; withReason?: boolean; disabled?: boolean; label: string;
}) {
  const tc = useTranslations("inventory.stock.common");
  const tw = useTranslations("inventory.stock.writeOffs");
  const locale = useLocale();
  const ui = useUiMessages();
  const search = useItemSearch(companyId, branchId);

  const update = (key: string, patch: Partial<EditorLine>) => onChange(lines.map((l) => (l.key === key ? { ...l, ...patch } : l)));

  async function add(item: LookupItem | null) {
    if (!item) return;
    const line = lineFor(item, locale);
    search.setQuery("");
    const next = [...lines, line];
    onChange(next);
    const stock = warehouseId ? await fetchItemStock(companyId, item.id, warehouseId) : null;
    if (stock?.trackBatches) onChange(next.map((l) => (l.key === line.key ? { ...l, trackBatches: true, batches: stock.batches } : l)));
  }

  const problemText = (l: EditorLine): string | undefined => {
    const p = problems[l.key];
    if (!p) return undefined;
    if (p === "item" || p === "qty" || p === "batch") return tc(`problems.${p}`);
    return undefined; // a malformed number is shown under its own field (QuantityInput)
  };

  return (
    <Stack>
      <ItemPicker label={tc("addItem")} hint={tc("pickHint")} query={search.query} onQueryChange={search.setQuery} options={search.options}
        onPick={(o) => void add(search.byId(o.id))} onEnter={(q) => void search.exact(q).then(add)} loading={search.loading}
        loadingLabel={tc("searching")} emptyLabel={tc("noItem")} countLabel={ui.pickerCount} disabled={disabled || !branchId} />
      {lines.length > 0 ? (
        <DataTable editable label={label} rows={lines} rowKey={(l) => l.key}
          rowError={(l, i) => problemText(l) ?? serverErrors[i + 1]} errorSummary={ui.tableErrors}
          columns={[
            { key: "item", header: tc("item"), kind: "name", cell: (l) => <Stack><Text as="span">{l.itemLabel}</Text><Text variant="code">{l.itemCode}</Text></Stack> },
            {
              key: "qty", header: tc("qty"), cell: (l) => (
                <QuantityInput labelHidden label={`${tc("qty")} — ${l.itemLabel}`} value={l.qty} onChange={(v) => update(l.key, { qty: v })} decimals={l.decimals} messages={ui.quantity}
                  units={l.units} unitValue={l.unitId} onUnitChange={(u) => update(l.key, { unitId: u })} unitLabel={`${tc("unit")} — ${l.itemLabel}`} disabled={disabled} />
              ),
            },
            {
              key: "batch", header: tc("batch"), cell: (l) => l.trackBatches ? (
                <Select labelHidden label={`${tc("batch")} — ${l.itemLabel}`} value={l.batchId} onChange={(e) => update(l.key, { batchId: e.target.value })} disabled={disabled}>
                  <option value="">{tc("chooseBatch")}</option>
                  {l.batches.map((b) => (
                    <option key={b.id} value={b.id}>
                      {tc("batchQty", { batch: b.batchNo, qty: fmtNum(b.qty ?? "0") })}{b.expiryDate ? ` · ${tc("batchExpiry", { date: fmtIsoDate(b.expiryDate) })}` : ""}
                    </option>
                  ))}
                </Select>
              ) : <Text variant="meta" as="span">—</Text>,
            },
            ...(withReason ? [{
              key: "reason", header: tw("lineReason"), cell: (l: EditorLine) => (
                <Select labelHidden label={`${tw("lineReason")} — ${l.itemLabel}`} value={l.reason} onChange={(e) => update(l.key, { reason: e.target.value })} disabled={disabled}
                  options={[{ value: "", label: tw("sameAsDoc") }, ...ADJUSTMENT_REASONS.map((r) => ({ value: r, label: tw(`reasons.${r}`) }))]} />
              ),
            }] : []),
            { key: "note", header: tc("note"), cell: (l) => <TextInput labelHidden label={`${tc("note")} — ${l.itemLabel}`} value={l.note} maxLength={400} onChange={(e) => update(l.key, { note: e.target.value })} disabled={disabled} /> },
            {
              key: "remove", header: tc("remove"), kind: "actions", cell: (l) => (
                <Button variant="ghost" disabled={disabled} onClick={() => onChange(lines.filter((x) => x.key !== l.key))}>×<SrOnly>{tc("removeLine", { item: l.itemLabel })}</SrOnly></Button>
              ),
            },
          ]} />
      ) : null}
      <Text variant="meta">{tc("lineCount", { count: lines.length })}</Text>
    </Stack>
  );
}
