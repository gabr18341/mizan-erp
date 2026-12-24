import { expect, it, vi } from "vitest";

// T009: a picture that arrives on the device reaches the grid beside the cards; the cards themselves (names, prices, marks of up to hundreds) are not made again.
const held = vi.hoisted(() => ({ urls: {} as Record<string, string>, t: Object.assign((k: string) => k, { has: () => true, raw: (k: string) => k }) }));
vi.mock("next-intl", () => ({ useTranslations: () => held.t, useLocale: () => "ar" }));
vi.mock("../components/use-thumbs", () => ({ useThumbs: () => held.urls }));

import { driveForm } from "@/lib/__tests__/form-driver";
import { catalogIndex } from "@/pos/catalog";
import type { LocalItem } from "@/pos/types";
import { ITEMS } from "@/pos/__tests__/fixtures";
import { PosBrowser } from "../components/PosBrowser";

it("the cards are not built again when pictures arrive, and are when a price changes", () => {
  const items = [{ ...ITEMS.a, thumb_path: "a.webp" }] as unknown as LocalItem[];
  const f = driveForm(<PosBrowser search={null} data={{ items, categories: null, units: [], stock: [] }} index={catalogIndex(items)} quick={[]} prices={{}} lines={[]}
    query="" filter={{ kind: "all" }} onFilter={() => {}} onAdd={() => {}} onUnits={() => {}} grid={null} />, { memo: true });
  const grid = () => f.elements().find((e) => "pictures" in e.props)!.props as { cards: { price: string | null }[]; pictures: Record<string, string> };
  const before = grid();
  expect(before.cards.length).toBeGreaterThan(0);
  held.urls = { "a.webp": "data:x" };
  const after = grid();
  expect(after.pictures).toBe(held.urls);
  expect(after.cards).toBe(before.cards);
  f.reprops({ prices: { [ITEMS.a.units[0].id]: "5" } });
  expect(grid().cards).not.toBe(before.cards);
});
