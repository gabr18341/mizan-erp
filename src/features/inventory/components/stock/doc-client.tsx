"use client";

// Client helpers shared by the stock document screens: server error -> messages (form, per line, per row), the item search behind
// ItemPicker, an item's batches in a warehouse, warnings with the "not available" wording of a replay.

import { useLocale, useTranslations } from "next-intl";
import { useCallback, useEffect, useRef, useState } from "react";
import { errorMessage, fieldMessage } from "@/lib/actions/error-message";
import type { ActionResult, Warning } from "@/lib/actions/result";
import type { PickerOption } from "@/components/ui/ItemPicker";
import { Warnings } from "@/components/ui/Restricted";
import type { LookupItem } from "@/types/inventory";
import type { ItemStock } from "@/types/stock";
import { fetchLookup } from "../lookup-client";

type FieldErr = { field: string; code: string; line?: number; row?: number } & Record<string, unknown>;

/** the extra keys of a field error as message values (fraction_base_qty: unit, qty, base_unit, base_qty) */
export const valuesOf = (e: Record<string, unknown>) =>
  Object.fromEntries(Object.entries(e).filter(([k, v]) => k !== "field" && k !== "code" && (typeof v === "string" || typeof v === "number"))) as Record<string, string | number>;

export type DocErrors = { form: string | null; fields: Record<string, string>; lines: Record<number, string>; rows: Record<number, Record<string, string>> };
export const NO_ERRORS: DocErrors = { form: null, fields: {}, lines: {}, rows: {} };

/** Turns a failed result into the form-level sentence plus the messages of each field, line (1-based) and row (1-based). */
export function useDocErrors() {
  const te = useTranslations("errors");
  return (result: ActionResult<unknown> | undefined | null, network?: boolean): DocErrors => {
    if (network) return { ...NO_ERRORS, form: te("network") };
    if (!result || result.ok) return NO_ERRORS;
    const errors = ((result.detail as { errors?: FieldErr[] } | undefined)?.errors ?? []);
    const out: DocErrors = { form: errorMessage(te, result), fields: {}, lines: {}, rows: {} };
    for (const e of errors) {
      const text = fieldMessage(te, e.field, e.code, valuesOf(e));
      if (e.line !== undefined) out.lines[e.line] = out.lines[e.line] ? `${out.lines[e.line]} · ${text}` : text;
      else if (e.row !== undefined) (out.rows[e.row] ??= {})[e.field] = text;
      else out.fields[e.field] = text;
    }
    // a validation error that no field on the screen shows is said at the form level
    if (result.code === "VALIDATION_FAILED" && errors.length > 0 && out.form === te("VALIDATION_FAILED")) {
      const first = errors.find((e) => e.line === undefined && e.row === undefined);
      if (first) out.form = fieldMessage(te, first.field, first.code, valuesOf(first));
    }
    return out;
  };
}

/** True when the failure is the server's "this request id was used for different content". */
export const isConflict = (r: ActionResult<unknown> | undefined) =>
  !!r && !r.ok && r.code === "VALIDATION_FAILED" && ((r.detail as { errors?: FieldErr[] } | undefined)?.errors ?? []).some((e) => e.field === "request_id" && e.code === "conflict");

/** The warnings of an RPC result. A replayed answer (`replayed: true`, warnings stored as null) shows "not available", never "none". */
export function DocWarnings({ data, warnings }: { data: unknown; warnings: Warning[] | undefined }) {
  const tc = useTranslations("inventory.stock.common");
  const replayed = (data as { replayed?: boolean; warnings?: unknown } | null)?.replayed === true && (data as { warnings?: unknown }).warnings === null;
  const list = replayed ? null : (warnings ?? []).map((w) => ({
    code: w.code, message: tc.has(`warning.${w.code}`) ? tc(`warning.${w.code}`) : tc("warning.other", { code: w.code }),
  }));
  return <Warnings warnings={list} unavailable={tc("warningsUnavailable")} />;
}

/** Debounced item search for ItemPicker (item_lookup through /api/inventory/lookup, scoped to the document's branch). */
export function useItemSearch(companyId: string, branchId: string | null) {
  const [query, setQueryState] = useState("");
  // every keystroke (or scanner burst) moves this on: a code's lookup clears the box only if nothing was typed since its Enter (I-6)
  const typed = useRef(0);
  const setQuery = useCallback((q: string) => { typed.current += 1; setQueryState(q); }, []);
  // Enter lookups run at once but hand their items over in the order the codes were entered
  const queue = useRef<Promise<void>>(Promise.resolve());
  const [items, setItems] = useState<LookupItem[]>([]);
  const [loading, setLoading] = useState(false);
  const locale = useLocale();
  useEffect(() => {
    const q = query.trim();
    if (!q || !branchId) return;
    const ctl = new AbortController();
    const timer = setTimeout(() => {
      setLoading(true);
      fetchLookup(companyId, q, { branchId, signal: ctl.signal })
        .then((r) => setItems(r.ok ? r.data.items : []))
        .catch(() => undefined)
        .finally(() => setLoading(false));
    }, 250);
    return () => { clearTimeout(timer); ctl.abort(); };
  }, [query, companyId, branchId]);
  const visible = query.trim() && branchId ? items : [];
  const options: PickerOption[] = visible.map((i) => ({ id: i.id, primary: locale === "en" && i.nameEn ? i.nameEn : i.nameAr, secondary: i.code, meta: i.units.find((u) => u.factor === "1")?.nameAr }));
  /** The exact item for a scanned code (Enter before the list arrived). */
  async function exact(code: string): Promise<LookupItem | null> {
    if (!branchId) return null;
    const r = await fetchLookup(companyId, code, { branchId }).catch(() => null);
    if (!r?.ok) return null;
    return r.data.items.find((i) => i.match === "barcode" || i.match === "code") ?? (r.data.items.length === 1 ? r.data.items[0] : null);
  }
  /**
   * A typed or scanned code confirmed with Enter: looked up now; `use` gets the item (or null) after every earlier Enter's item, so two
   * fast scans are added in scan order. The box is cleared then only if nothing was typed since this Enter: a second code typed meanwhile
   * stays, to be looked up on its own Enter (I-6). An unknown code is never cleared: it stays in the box with the picker's "no item"
   * feedback, so a mistyped or unknown barcode does not vanish silently (M5-1).
   */
  function enter(code: string, use: (item: LookupItem | null) => void) {
    const at = typed.current;
    const found = exact(code);
    queue.current = queue.current.then(() => found).then((item) => {
      if (item && typed.current === at) setQueryState("");
      use(item);
    }).catch(() => undefined);
  }
  return { query, setQuery, items: visible, options, loading, exact, enter, byId: (id: string) => items.find((i) => i.id === id) ?? null };
}

/** An item's batches (with quantities) in one warehouse: GET /api/inventory/item-stock. Null when it cannot be read. */
export async function fetchItemStock(companyId: string, itemId: string, warehouseId: string): Promise<ItemStock | null> {
  const sp = new URLSearchParams({ company: companyId, item: itemId, warehouse: warehouseId });
  try {
    const res = await fetch(`/api/inventory/item-stock?${sp}`, { headers: { Accept: "application/json" } });
    const body = (await res.json()) as ActionResult<ItemStock>;
    return body.ok ? body.data : null;
  } catch {
    return null;
  }
}

/** An item's average cost per BASE unit (a cost holder's receipt line starts from it): null avgBase = no known cost; null = not readable now. */
export async function fetchItemCost(companyId: string, itemId: string): Promise<{ avgBase: string | null } | null> {
  const sp = new URLSearchParams({ company: companyId, item: itemId });
  try {
    const res = await fetch(`/api/inventory/item-cost?${sp}`, { headers: { Accept: "application/json" } });
    const body = (await res.json()) as ActionResult<{ avgCostBase: string | null }>;
    return body.ok ? { avgBase: body.data.avgCostBase } : null;
  } catch {
    return null;
  }
}

/** A key that stays the same for one user intent (the request id) and changes after a success or a conflict. */
export function useIntentKey() {
  const ref = useRef<string | null>(null);
  return {
    get(): string { ref.current ??= crypto.randomUUID(); return ref.current; },
    reset() { ref.current = null; },
  };
}

/** Design previews only (the real pages never pass `preview`): how long a previewed save takes, like a slow line. */
export const PREVIEW_SAVE_MS = 3000;
/** Design previews only: a draft save that answers «saved» after PREVIEW_SAVE_MS, so the pending state and the re-read can be seen. */
export function previewSaved(data: { id: string; number: string }): Promise<ActionResult<unknown>> {
  return new Promise((done) => setTimeout(() => done({ ok: true, data, warnings: [] }), PREVIEW_SAVE_MS));
}
