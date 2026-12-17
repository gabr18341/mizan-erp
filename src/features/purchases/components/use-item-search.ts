"use client";

import { useRef, useState } from "react";
import type { PickerOption } from "@/components/ui/ItemPicker";
import { fetchLookup } from "@/features/inventory/components/lookup-client";
import type { LookupItem } from "@/types/inventory";

/**
 * The item search of a purchase screen (an order, an invoice): typed text is looked up after a pause (item_lookup through
 * /api/inventory/lookup), stock items only; Enter (a scanner) resolves the exact barcode or code at once and adds it. `notFound` / `failed`
 * are the sentences the caller shows.
 */
export function useItemSearch(companyId: string, branchId: string | null, onAdd: (item: LookupItem) => void, words: { notFound: (code: string) => string; failed: string }) {
  const [query, setQuery] = useState("");
  const [options, setOptions] = useState<LookupItem[]>([]);
  const [looking, setLooking] = useState(false);
  const [note, setNote] = useState<string | null>(null);
  const timer = useRef<ReturnType<typeof setTimeout> | null>(null);

  async function lookup(q: string, exact: boolean) {
    setLooking(true);
    try {
      const r = await fetchLookup(companyId, q.trim(), { branchId: branchId ?? undefined });
      const items = r.ok ? r.data.items.filter((i) => i.kind === "stock") : [];
      if (exact) {
        const hit = items.find((i) => i.match === "barcode" || i.code === q.trim()) ?? (items.length === 1 ? items[0] : null);
        if (hit) { setQuery(""); setOptions([]); onAdd(hit); } else setNote(words.notFound(q.trim()));
      } else setOptions(items);
    } catch {
      setNote(words.failed);
    } finally {
      setLooking(false);
    }
  }

  return {
    query, looking, note,
    options: options.map((i): PickerOption => ({ id: i.id, primary: i.nameAr, secondary: i.code })),
    search(q: string) {
      setQuery(q);
      setNote(null);
      if (timer.current) clearTimeout(timer.current);
      if (q.trim().length < 2) { setOptions([]); return; }
      timer.current = setTimeout(() => void lookup(q, false), 300);
    },
    enter: (q: string) => void lookup(q, true),
    pick(o: PickerOption) {
      const it = options.find((i) => i.id === o.id);
      if (!it) return;
      setQuery("");
      setOptions([]);
      onAdd(it);
    },
  };
}
