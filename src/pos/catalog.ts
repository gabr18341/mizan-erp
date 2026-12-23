// The till's product browser (no scanner needed): which cards the grid shows for a search and a filter chip, the category chips, the
// quantity already in the cart per card and the out-of-stock hint. Pure functions over the device's rows (no IndexedDB, no React), so the
// same rules serve the screen, the scanner's name fallback and the tests.
import Decimal from "decimal.js";
import { dropHidden } from "@/lib/search/number-term";
import { normalizeDigits } from "./client-service";
import type { Dec, LocalItem, ServerCategory } from "./types";

export type QuickButtonRow = { id: string; item_id: string; item_unit_id: string | null; label: string | null; position: number };

/** «الكل», «المفضلة» (the quick buttons the back office set for the branch), or one category with its sub-categories. */
export type CatalogFilter = { kind: "all" } | { kind: "favourites" } | { kind: "category"; id: string };

/** One card of the grid: an item in one of its units; label = a quick button's own label. */
export type CatalogCard = { key: string; item: LocalItem; unitId: string; label: string | null };

const MARKS = /[ً-ٰٟـ]/g; // harakat, superscript alef, tatweel
const ALEF = /[آأإٱ]/g; // آ أ إ ٱ

/**
 * A search key: Arabic-Indic / Persian digits as ASCII, lower case, no harakat or tatweel, one alef, ى as ي, ة as ه, ؤ as و, ئ as ي, single
 * spaces. «أرز», «ارز» and «الأرز» all contain «ارز»; «زيت ١ لتر» matches «زيت 1 لتر».
 */
export function searchKey(s: string): string {
  return dropHidden(normalizeDigits(s))
    .normalize("NFKC")
    .toLowerCase()
    .replace(MARKS, "")
    .replace(ALEF, "ا")
    .replace(/ى/g, "ي")
    .replace(/ة/g, "ه")
    .replace(/ؤ/g, "و")
    .replace(/ئ/g, "ي")
    .replace(/\s+/g, " ")
    .trim();
}

/** The item's base unit row (item_units.id), else its first unit; null = an item without units (never sellable). */
export function baseUnitId(item: LocalItem): string | null {
  return (item.units.find((u) => u.unit_id === item.base_unit_id) ?? item.units[0])?.id ?? null;
}

/** T009: the unit a card and a search add: the item's default sale unit while it still has it, else its base unit. */
export function saleUnitId(item: LocalItem): string | null {
  return (item.sale_unit_id ? item.units.find((u) => u.unit_id === item.sale_unit_id)?.id : undefined) ?? baseUnitId(item);
}

/** T009: the till offers it: active and for sale (an older server says nothing: for sale). */
export const offered = (item: LocalItem): boolean => item.is_active && item.is_sellable !== false;

/**
 * Each category's chip: the top of its branch among the categories the device holds (a category whose parent is not among them is a
 * top). A chip selects its whole branch. Safe against a cycle in bad data.
 */
export function categoryRoots(categories: ServerCategory[]): Map<string, string> {
  const byId = new Map(categories.map((c) => [c.id, c]));
  const out = new Map<string, string>();
  for (const c of categories) {
    let cur = c;
    const seen = new Set<string>([cur.id]);
    while (cur.parent_id && byId.has(cur.parent_id) && !seen.has(cur.parent_id)) {
      cur = byId.get(cur.parent_id)!;
      seen.add(cur.id);
    }
    out.set(c.id, cur.id);
  }
  return out;
}

/**
 * The category chips: the top categories (in the server's order) with at least one active item in their branch. No categories (an
 * older server sent none) = no chips; the till still offers «الكل» and «المفضلة».
 */
export function categoryChips(categories: ServerCategory[] | null | undefined, items: LocalItem[]): ServerCategory[] {
  if (!categories || categories.length === 0) return [];
  const roots = categoryRoots(categories);
  const used = new Set<string>();
  for (const it of items) {
    if (!offered(it) || !it.category_id) continue;
    const r = roots.get(it.category_id);
    if (r) used.add(r);
  }
  return categories.filter((c) => roots.get(c.id) === c.id && used.has(c.id));
}

/** An item's search keys, computed once per catalogue load (catalogIndex): its names and its code. */
type Keys = { hay: string[]; code: string };

const itemKeys = (item: LocalItem): Keys => {
  const code = searchKey(item.code);
  return { hay: [searchKey(item.name_ar), searchKey(item.name_en ?? ""), code].filter(Boolean), code };
};

/**
 * The catalogue prepared once per load (and per language): the items for sale sorted by name, each item's search keys. A search
 * then compares strings only (no normalising per item per keystroke): thousands of items filter within a frame.
 */
export type CatalogIndex = { locale: string; sorted: LocalItem[]; keys: Map<string, Keys> };

export function catalogIndex(items: LocalItem[], locale = "ar"): CatalogIndex {
  const sorted = items.filter((i) => offered(i) && i.units.length > 0);
  const keys = new Map(sorted.map((i) => [i.id, itemKeys(i)]));
  const coll = new Intl.Collator(locale === "en" ? "en" : "ar");
  const names = new Map(sorted.map((i) => [i.id, displayName(i, locale)]));
  sorted.sort((a, b) => coll.compare(names.get(a.id)!, names.get(b.id)!));
  return { locale, sorted, keys };
}

function cardKeys(card: CatalogCard, index?: CatalogIndex): Keys {
  const k = index?.keys.get(card.item.id) ?? itemKeys(card.item);
  return card.label ? { hay: [...k.hay, searchKey(card.label)].filter(Boolean), code: k.code } : k;
}

function rankWith(k: Keys, q: string): 0 | 1 | 2 | null {
  if (!q) return 2;
  if (!q.split(" ").every((w) => k.hay.some((h) => h.includes(w)))) return null;
  if (k.code === q) return 0;
  return k.hay.some((h) => h.startsWith(q)) ? 1 : 2;
}

/** 0 = the code exactly, 1 = a name or the code starts with the search, 2 = every word is somewhere; null = no match. */
export function matchRank(card: CatalogCard, query: string, index?: CatalogIndex): 0 | 1 | 2 | null {
  return rankWith(cardKeys(card, index), searchKey(query));
}

/** The name a card and a line show: the English name in English when the item has one, else the Arabic name. */
export function displayName(item: Pick<LocalItem, "name_ar" | "name_en">, locale: string): string {
  return locale === "en" && item.name_en ? item.name_en : item.name_ar;
}

/**
 * The cards of a filter chip, before any search. «المفضلة»: one card per quick button in its order, in the button's unit (the item's
 * sale unit when it names none) with its label; «الكل» and a category: one card per item for sale in its sale unit, by name (the index's order).
 */
export function filterCards(index: CatalogIndex, input: { quick: QuickButtonRow[]; categories?: ServerCategory[] | null; filter: CatalogFilter }): CatalogCard[] {
  if (input.filter.kind === "favourites") {
    const byId = new Map(index.sorted.map((i) => [i.id, i]));
    return [...input.quick]
      .sort((a, b) => a.position - b.position)
      .flatMap((q): CatalogCard[] => {
        const item = byId.get(q.item_id);
        if (!item) return [];
        const unitId = q.item_unit_id && item.units.some((u) => u.id === q.item_unit_id) ? q.item_unit_id : saleUnitId(item);
        return unitId ? [{ key: `q:${q.id}`, item, unitId, label: q.label?.trim() ? q.label : null }] : [];
      });
  }
  let pool = index.sorted;
  if (input.filter.kind === "category") {
    const roots = categoryRoots(input.categories ?? []);
    const id = input.filter.id;
    pool = pool.filter((i) => !!i.category_id && roots.get(i.category_id) === id);
  }
  return pool.map((item) => ({ key: `i:${item.id}`, item, unitId: saleUnitId(item)!, label: null }));
}

/**
 * A search over a chip's cards: those whose names / code / label hold every word (Arabic letters and digits normalised: searchKey), the
 * exact code first, then those that start with it, then the rest in the chip's order. rank is each card's match (0 = the exact code).
 */
export function searchCards(cards: CatalogCard[], query: string, index?: CatalogIndex): { card: CatalogCard; rank: 0 | 1 | 2 }[] {
  const q = searchKey(query);
  if (!q) return cards.map((card) => ({ card, rank: 2 as const }));
  const out: { card: CatalogCard; rank: 0 | 1 | 2; i: number }[] = [];
  for (let i = 0; i < cards.length; i++) {
    const rank = rankWith(cardKeys(cards[i], index), q);
    if (rank !== null) out.push({ card: cards[i], rank, i });
  }
  return out.sort((a, b) => a.rank - b.rank || a.i - b.i).map(({ card, rank }) => ({ card, rank }));
}

/** filterCards then searchCards in one call (the tests, a one-off lookup); the screen keeps the index and the chip's cards between keys. */
export function catalogCards(input: {
  items: LocalItem[];
  quick: QuickButtonRow[];
  categories?: ServerCategory[] | null;
  filter: CatalogFilter;
  query: string;
  locale?: string;
  index?: CatalogIndex;
}): CatalogCard[] {
  const index = input.index ?? catalogIndex(input.items, input.locale ?? "ar");
  return searchCards(filterCards(index, input), input.query, index).map((x) => x.card);
}

/** The quantity of each unit already in the cart (all its lines together): the card's badge. */
export function cartQtyByUnit(lines: { item_unit_id: string; qty: Dec }[]): Record<string, Dec> {
  const sum = new Map<string, Decimal>();
  for (const l of lines) sum.set(l.item_unit_id, (sum.get(l.item_unit_id) ?? new Decimal(0)).plus(l.qty));
  return Object.fromEntries([...sum].map(([k, v]) => [k, v.toString()]));
}

/**
 * The items the device's stock rows (the bootstrap's sales warehouse) show at zero or below: a quiet hint on the card, never a block (the
 * server's rules decide). A service is never out of stock; with no stock row on the device at all nothing is hinted.
 */
export function outOfStock(items: LocalItem[], stock: { item_id: string; qty: Dec }[]): Set<string> {
  if (stock.length === 0) return new Set();
  const total = new Map<string, Decimal>();
  for (const s of stock) total.set(s.item_id, (total.get(s.item_id) ?? new Decimal(0)).plus(s.qty));
  return new Set(items.filter((i) => i.kind === "stock" && (total.get(i.id) ?? new Decimal(0)).lte(0)).map((i) => i.id));
}
