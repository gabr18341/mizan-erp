"use client";

import { useLocale, useTranslations } from "next-intl";
import { useRef, useState } from "react";
import type { PickerOption } from "@/components/ui/ItemPicker";
import { fetchLookup } from "@/features/inventory/components/lookup-client";
import { optionPicture } from "@/features/inventory/components/ItemThumb";
import type { LookupItem, LookupUse } from "@/types/inventory";

/**
 * The item search of a purchase screen (an order, an invoice): typed text is looked up after a pause (item_lookup through
 * /api/inventory/lookup), stock items only; Enter (a scanner) resolves the exact barcode or code at once and adds it. `notFound` / `failed`
 * are the sentences the caller shows. `use` (T009): an order and an invoice are not offered what is not bought; a return is (it was bought once).
 */
export function useItemSearch(companyId: string, branchId: string | null, onAdd: (item: LookupItem) => void, words: { notFound: (code: string) => string; failed: string }, use?: LookupUse) {
  const t = useTranslations("inventory.lookup");
  const locale = useLocale();
  const [query, setQuery] = useState("");
  const [options, setOptions] = useState<LookupItem[]>([]);
  const [looking, setLooking] = useState(false);
  const [note, setNote] = useState<string | null>(null);
  const timer = useRef<ReturnType<typeof setTimeout> | null>(null);

  async function lookup(q: string, exact: boolean) {
    setLooking(true);
    try {
      const r = await fetchLookup(companyId, q.trim(), { branchId: branchId ?? undefined, use });
      const items = r.ok ? r.data.items.filter((i) => i.kind === "stock") : [];
      if (exact) {
        const hit = items.find((i) => i.match === "barcode" || i.code === q.trim()) ?? (items.length === 1 ? items[0] : null);
        if (hit) { setQuery(""); setOptions([]); onAdd(hit); } else setNote(r.ok && r.data.notOffered ? t("notBought", { name: locale === "en" && r.data.notOffered.nameEn ? r.data.notOffered.nameEn : r.data.notOffered.nameAr, code: r.data.notOffered.code }) : words.notFound(q.trim()));
      } else setOptions(items);
    } catch {
      setNote(words.failed);
    } finally {
      setLooking(false);
    }
  }

  return {
    query, looking, note,
    options: options.map((i): PickerOption => ({ id: i.id, primary: i.nameAr, secondary: i.code, ...(i.description ? { note: i.description } : {}), picture: optionPicture(companyId, options, i.thumbPath) })),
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
