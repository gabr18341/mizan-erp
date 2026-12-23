"use client";

import { useLocale, useTranslations } from "next-intl";
import { useMemo, useState } from "react";
import type { ReactNode, Ref } from "react";
import { Button } from "@/components/ui/Button";
import { Link } from "@/components/ui/Link";
import { PosChips, PosProductGrid, PosTools } from "@/components/ui/PosCatalog";
import type { PosCardView, PosGridHandle } from "@/components/ui/PosCatalog";
import { Text } from "@/components/ui/text";
import { cartQtyByUnit, categoryChips, displayName, filterCards, outOfStock, searchCards } from "@/pos/catalog";
import type { CatalogCard, CatalogFilter, CatalogIndex, QuickButtonRow } from "@/pos/catalog";
import { money, qty as fmtQty } from "@/pos/print/receipt-core";
import type { ThumbStore } from "@/pos/item-thumbs";
import { useThumbs } from "./use-thumbs";
import type { Dec, LocalItem, ServerCategory, ServerUnit } from "@/pos/types";

/** What the till holds for the browser (read from IndexedDB whenever a bootstrap or delta changed it). */
export type PosCatalogData = {
  items: LocalItem[];
  /** null = an older server sent none: only «الكل» and «المفضلة» */
  categories: ServerCategory[] | null;
  units: ServerUnit[];
  stock: { item_id: string; qty: Dec }[];
};

/** cards drawn at first (and added per «عرض المزيد»): a large catalogue never puts thousands of buttons on the page at once */
const PAGE = 120;

export const filterId = (f: CatalogFilter) => (f.kind === "category" ? `c:${f.id}` : f.kind);
const filterOf = (id: string): CatalogFilter => (id.startsWith("c:") ? { kind: "category", id: id.slice(2) } : id === "favourites" ? { kind: "favourites" } : { kind: "all" });

export function unitName(units: ServerUnit[], unitId: string, locale: string): string {
  const u = units.find((x) => x.id === unitId);
  return u ? displayName(u, locale) : "";
}

/**
 * The product browser (feat/pos-manual-entry): the scan / search field (`search`, owned by the till: the scanner types into it), the
 * filter chips and the cards. A card adds one of its unit (onAdd); a card of an item with several units offers the others (onUnits).
 * `index` is the catalogue prepared once per load (catalogIndex: sorted, search keys computed).
 */
export function PosBrowser({ search, data, index, quick, prices, lines, query, filter, onFilter, onAdd, onUnits, grid, setup, thumbs = null }: {
  search: ReactNode;
  data: PosCatalogData;
  index: CatalogIndex;
  quick: QuickButtonRow[];
  prices: Record<string, Dec | null>;
  lines: { item_unit_id: string; qty: Dec }[];
  query: string;
  filter: CatalogFilter;
  onFilter: (f: CatalogFilter) => void;
  onAdd: (card: CatalogCard, via: "keyboard" | "mouse" | "touch") => void;
  onUnits: (item: LocalItem) => void;
  grid: Ref<PosGridHandle>;
  /** T009: the device's own copies of the items' pictures */
  thumbs?: ThumbStore | null;
  /**
   * Where the items and the quick buttons are set up (review M4): links for a cashier who may do it there, null = the sentence only
   * (the page itself checks the right again).
   */
  setup?: { items: string | null; quick: string | null };
}) {
  const t = useTranslations("pos");
  const locale = useLocale();
  const chips = useMemo(() => categoryChips(data.categories, data.items), [data.categories, data.items]);

  const chipItems = useMemo(() => [
    { id: "all", label: t("browser.all") },
    ...(quick.length > 0 ? [{ id: "favourites", label: t("browser.favourites"), icon: "star" as const }] : []),
    ...chips.map((c) => ({ id: `c:${c.id}`, label: displayName(c, locale) })),
  ], [t, quick.length, chips, locale]);
  // the filter in force: the chosen chip, or «الكل» when that chip is gone (its category emptied, the quick buttons removed)
  const effective: CatalogFilter = chipItems.some((c) => c.id === filterId(filter)) ? filter : { kind: "all" };
  const effectiveId = filterId(effective);

  // the chip's cards (sorted once per catalogue and chip), then the search over them (per key typed)
  const pool = useMemo(
    () => filterCards(index, { quick, categories: data.categories, filter: filterOf(effectiveId) }),
    [index, quick, data.categories, effectiveId],
  );
  const cards = useMemo(() => searchCards(pool, query, index).map((x) => x.card), [pool, query, index]);
  const [shown, setShown] = useState({ at: "", count: PAGE });
  const at = `${effectiveId}\u0000${query}`;
  const limit = shown.at === at ? shown.count : PAGE; // a new chip or search starts again from the first page
  const visible = useMemo(() => cards.slice(0, limit), [cards, limit]);

  const empty = useMemo(() => outOfStock(data.items, data.stock), [data.items, data.stock]);
  const cartKey = lines.map((l) => `${l.item_unit_id}:${l.qty}`).join("|");
  // eslint-disable-next-line react-hooks/exhaustive-deps -- cartKey stands for `lines` (a new array on every render, the same content)
  const inCart = useMemo(() => cartQtyByUnit(lines), [cartKey]);
  const byKey = useMemo(() => new Map(visible.map((c) => [c.key, c])), [visible]);

  // T009: the cards have a place for a picture only in a company that has pictures at all
  const pictures = useMemo(() => index.sorted.some((i) => i.thumb_path), [index]);
  const urls = useThumbs(pictures ? thumbs : null, useMemo(() => visible.flatMap((c) => c.item.thumb_path ?? []), [visible]));

  const views: PosCardView[] = useMemo(() => visible.map((c) => {
    const name = c.label ?? displayName(c.item, locale);
    const unit = c.item.units.find((u) => u.id === c.unitId);
    const isBase = unit?.unit_id === c.item.base_unit_id;
    const price = prices[c.unitId];
    const q = inCart[c.unitId];
    return {
      key: c.key,
      name,
      picture: pictures ? { src: (c.item.thumb_path && urls[c.item.thumb_path]) || null } : null,
      code: c.item.code,
      price: price === undefined || price === null ? null : money(price),
      unit: isBase ? null : unitName(data.units, unit?.unit_id ?? "", locale),
      marks: [
        ...(c.item.is_weighed ? [{ icon: "scale" as const, text: t("browser.weighed") }] : []),
        ...(c.item.kind === "service" ? [{ icon: "clock" as const, text: t("browser.service") }] : []),
      ],
      stockHint: empty.has(c.item.id) ? t("browser.outOfStock") : null,
      inCart: q ? { value: fmtQty(q), label: t("browser.inCart", { qty: fmtQty(q) }) } : null,
      units: c.item.units.length > 1 ? { label: t("browser.units", { name: displayName(c.item, locale) }) } : null,
    };
  }), [visible, prices, inCart, empty, data.units, locale, t, pictures, urls]);

  const filterName = chipItems.find((c) => c.id === effectiveId)?.label ?? "";
  const emptyView = data.items.length === 0 ? (
    <>
      <Text variant="meta">{t("browser.noItems")}</Text>
      {setup?.items ? <Link href={setup.items} newTab>{t("browser.openItems")}</Link> : null}
    </>
  )
    : (
      <>
        <Text variant="meta">{effective.kind === "all" ? t("browser.emptyAll") : t("browser.empty", { filter: filterName })}</Text>
        {effective.kind !== "all" ? <Button onClick={() => onFilter({ kind: "all" })}>{t("browser.searchAll")}</Button> : null}
      </>
    );

  return (
    <>
      <PosTools>
        {search}
        {chipItems.length > 1 ? <PosChips label={t("browser.chips")} items={chipItems} active={effectiveId} onSelect={(id) => onFilter(filterOf(id))} /> : null}
        {/* no quick buttons, so no «المفضلة» chip: where they are set up (review M4) */}
        {quick.length === 0 && data.items.length > 0 ? (
          <Text variant="meta">
            {t("browser.noQuick")}
            {setup?.quick ? <>{" "}<Link href={setup.quick} newTab>{t("browser.openQuick")}</Link></> : null}
          </Text>
        ) : null}
      </PosTools>
      <PosProductGrid
        label={t("browser.label")}
        cards={views}
        priceMissing={t("browser.noPrice")}
        empty={emptyView}
        handle={grid}
        onAdd={(key, via) => { const c = byKey.get(key); if (c) onAdd(c, via); }}
        onUnits={(key) => { const c = byKey.get(key); if (c) onUnits(c.item); }}
      />
      {cards.length > visible.length ? (
        <Button onClick={() => setShown({ at, count: limit + PAGE })}>
          {t("browser.more", { shown: visible.length, total: cards.length })}
        </Button>
      ) : null}
    </>
  );
}
