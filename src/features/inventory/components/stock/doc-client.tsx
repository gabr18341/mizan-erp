"use client";

// Client helpers shared by the stock document screens: server error -> messages (form, per line, per row), the item search behind
// ItemPicker, an item's batches in a warehouse, warnings with the "not available" wording of a replay.

import { useLocale, useTranslations } from "next-intl";
import { useCallback, useEffect, useRef, useState } from "react";
import type { ReactNode } from "react";
import { useNotify } from "@/lib/hooks/useNotify";
import { recordedIn, requestConflict } from "@/lib/actions/recorded-read";
import type { ActionResult, Warning } from "@/lib/actions/result";
import type { PickerOption } from "@/components/ui/ItemPicker";
import type { LookupItem, LookupResult, LookupUse } from "@/types/inventory";
import type { ItemStock } from "@/types/stock";
import { optionPicture } from "../ItemThumb";
import { fetchLookup } from "../lookup-client";
import { docErrorsOf } from "./doc-errors";
import type { DocErrorOpts, DocErrors } from "./doc-errors";

export { NO_ERRORS, valuesOf } from "./doc-errors";
export type { DocErrors } from "./doc-errors";

/** The hook form: the `errors` translator of the page's locale. */
export function useDocErrors() {
  const te = useTranslations("errors");
  return (result: ActionResult<unknown> | undefined | null, network?: boolean, opts?: DocErrorOpts): DocErrors => docErrorsOf(te, result, network, opts);
}

/** True when the failure settles the request id: it was used for different content, or for a document cancelled since (named). */
export const isConflict = (r: ActionResult<unknown> | undefined) => requestConflict(r) || recordedIn(r) !== null;

/** What an earlier save of this form made, said in the form: its number, and that it was cancelled if it was. */
export function useSavedBefore() {
  const tc = useTranslations("inventory.stock.common");
  const te = useTranslations("errors");
  return (r: ActionResult<unknown>): string => {
    const label = recordedIn(r)?.label ?? "none";
    return requestConflict(r) && recordedIn(r)?.status !== "cancelled" ? tc("requestConflict", { label }) : te("recorded.cancelled", { label });
  };
}

/**
 * Says the warnings of an RPC's answer as ONE orange note, a line for each (T014-2). A replayed answer (`replayed: true`, warnings stored as
 * null) says «not available», never «none». `lines`: sentences the screen words itself; `action`: the way to what they ask for.
 */
export function useSayWarnings() {
  const tc = useTranslations("inventory.stock.common");
  const notify = useNotify();
  return (data: unknown, warnings: Warning[] | undefined, more: { lines?: string[]; action?: ReactNode } = {}) => {
    const replayed = (data as { replayed?: boolean; warnings?: unknown } | null)?.replayed === true && (data as { warnings?: unknown }).warnings === null;
    const list = replayed ? [tc("warningsUnavailable")]
      : [...(more.lines ?? []), ...(warnings ?? []).map((w) => (tc.has(`warning.${w.code}`) ? tc(`warning.${w.code}`) : tc("warning.other", { code: w.code })))];
    if (list.length === 1) notify.warning(list[0], { action: more.action });
    else if (list.length) notify.warning(tc("warningsHead"), { list, action: more.action });
  };
}

/**
 * Debounced item search for ItemPicker (item_lookup through /api/inventory/lookup, scoped to the document's branch). `listId` = the price
 * list the prices come from (the sale form passes the customer's list, S21); absent = the company's default list. `use` (T009): a sale is not offered what
 * is not for sale; an item left out though its very code or barcode was given is `notOffered`, for the screen to say why it is not there.
 */
export function useItemSearch(companyId: string, branchId: string | null, listId?: string, use?: LookupUse) {
  const [query, setQueryState] = useState("");
  // every keystroke (or scanner burst) moves this on: a code's lookup clears the box only if nothing was typed since its Enter (I-6)
  const typed = useRef(0);
  const setQuery = useCallback((q: string) => { typed.current += 1; setQueryState(q); }, []);
  // Enter lookups run at once but hand their items over in the order the codes were entered
  const queue = useRef<Promise<void>>(Promise.resolve());
  const [items, setItems] = useState<LookupItem[]>([]);
  const [out, setOut] = useState<{ q: string; item: NonNullable<LookupResult["notOffered"]> } | null>(null);
  const [loading, setLoading] = useState(false);
  const locale = useLocale();
  // results priced from another list are never offered (review I-1): a new list clears them until its own answer comes
  const [itemsList, setItemsList] = useState(listId);
  if (itemsList !== listId) { setItemsList(listId); setItems([]); }
  useEffect(() => {
    const q = query.trim();
    if (!q || !branchId) return;
    const ctl = new AbortController();
    const timer = setTimeout(() => {
      setLoading(true);
      fetchLookup(companyId, q, { branchId, listId, use, signal: ctl.signal })
        .then((r) => { setItems(r.ok ? r.data.items : []); setOut(r.ok && r.data.notOffered ? { q, item: r.data.notOffered } : null); })
        // a failed search shows nothing rather than the last answer (priced from another list, review I-1); a cancel keeps it
        .catch((e: unknown) => { if ((e as { name?: string } | null)?.name !== "AbortError") setItems([]); })
        .finally(() => setLoading(false));
    }, 250);
    return () => { clearTimeout(timer); ctl.abort(); };
  }, [query, companyId, branchId, listId, use]);
  const visible = query.trim() && branchId ? items : [];
  const options: PickerOption[] = visible.map((i) => ({ id: i.id, primary: locale === "en" && i.nameEn ? i.nameEn : i.nameAr, secondary: i.code, meta: i.units.find((u) => u.factor === "1")?.nameAr,
    ...(i.description ? { note: i.description } : {}), picture: optionPicture(companyId, visible, i.thumbPath) }));
  /** The exact item for a scanned code (Enter before the list arrived). */
  async function exact(code: string): Promise<LookupItem | null> {
    if (!branchId) return null;
    const r = await fetchLookup(companyId, code, { branchId, listId, use }).catch(() => null);
    if (!r?.ok) return null;
    if (r.data.notOffered) setOut({ q: code, item: r.data.notOffered });
    return r.data.items.find((i) => i.match === "barcode" || i.match === "code") ?? (r.data.items.length === 1 ? r.data.items[0] : null);
  }
  /**
   * A typed or scanned code confirmed with Enter: looked up now; `take` gets the item (or null) after every earlier Enter's item, so two
   * fast scans are added in scan order. The box is cleared then only if nothing was typed since this Enter: a second code typed meanwhile
   * stays, to be looked up on its own Enter (I-6). An unknown code is never cleared: it stays in the box with the picker's "no item"
   * feedback, so a mistyped or unknown barcode does not vanish silently (M5-1).
   */
  function enter(code: string, take: (item: LookupItem | null) => void) {
    const at = typed.current;
    const found = exact(code);
    queue.current = queue.current.then(() => found).then((item) => {
      if (item && typed.current === at) setQueryState("");
      take(item);
    }).catch(() => undefined);
  }
  return { query, setQuery, notOffered: out && out.q === query.trim() ? out.item : null, items: visible, options, loading, exact, enter, byId: (id: string) => items.find((i) => i.id === id) ?? null };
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
