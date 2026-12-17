import { describe, expect, it } from "vitest";
import { filterOptions, groupOptions } from "@/components/ui/search-select-model";
import { categoryOptions, flattenTree, subtreeIds } from "../category-tree";

const c = (id: string, parentId: string | null, nameAr: string, isActive = true) => ({ id, parentId, nameAr, nameEn: null, isActive });
const CATS = [
  c("food", null, "مواد غذائية"),
  c("drinks", "food", "مشروبات"),
  c("juice", "drinks", "عصائر"),
  c("clean", null, "منظفات"),
];

describe("category tree", () => {
  it("subtreeIds is the category and every descendant", () => {
    expect(subtreeIds(CATS, "food").sort()).toEqual(["drinks", "food", "juice"]);
    expect(subtreeIds(CATS, "clean")).toEqual(["clean"]);
  });

  it("subtreeIds survives a data cycle", () => {
    const cyc = [c("a", "b", "أ"), c("b", "a", "ب")];
    expect(subtreeIds(cyc, "a").sort()).toEqual(["a", "b"]);
  });

  it("flattenTree lists parents before children with their depth, siblings by name", () => {
    expect(flattenTree(CATS).map((x) => [x.cat.id, x.depth])).toEqual([["clean", 0], ["food", 0], ["drinks", 1], ["juice", 2]]);
  });
});

describe("categoryOptions: the tree for a searchable picker (SearchSelect)", () => {
  it("keeps the tree order; a sub-category is grouped under its parents' path instead of dashes", () => {
    expect(categoryOptions(CATS, "ar")).toEqual([
      { value: "clean", label: "منظفات" },
      { value: "food", label: "مواد غذائية" },
      { value: "drinks", label: "مشروبات", group: "مواد غذائية", keywords: "مواد غذائية" },
      { value: "juice", label: "عصائر", group: "مواد غذائية › مشروبات", keywords: "مواد غذائية مشروبات" },
    ]);
    expect(categoryOptions(CATS, "ar").some((o) => o.label.includes("—"))).toBe(false);
  });

  it("top categories come first without a heading, then each parent's children under its path", () => {
    const groups = groupOptions(categoryOptions(CATS, "ar")).map((g) => [g.group, g.items.map((o) => o.value)]);
    expect(groups).toEqual([[undefined, ["clean", "food"]], ["مواد غذائية", ["drinks"]], ["مواد غذائية › مشروبات", ["juice"]]]);
  });

  it("typing a parent's name finds its sub-categories too (the path is a keyword), spelling folded", () => {
    expect(filterOptions(categoryOptions(CATS, "ar"), "مشروبات").map((o) => o.value)).toEqual(["drinks", "juice"]);
    // ئ is folded to ي: «عصاير» as typed on a phone finds «عصائر»
    expect(filterOptions(categoryOptions(CATS, "ar"), "عصاير").map((o) => o.value)).toEqual(["juice"]);
    expect(filterOptions(categoryOptions(CATS, "ar"), "منظف").map((o) => o.value)).toEqual(["clean"]);
  });

  it("English names when the page is English, the Arabic name kept as a keyword; a missing English name falls back", () => {
    const en = [{ ...CATS[0], nameEn: "Food" }, { ...CATS[1], nameEn: "Drinks" }];
    expect(categoryOptions(en, "en")).toEqual([
      { value: "food", label: "Food", keywords: "مواد غذائية" },
      { value: "drinks", label: "Drinks", group: "Food", keywords: "Food مشروبات" },
    ]);
    expect(categoryOptions([CATS[3]], "en")).toEqual([{ value: "clean", label: "منظفات" }]);
  });

  it("a row whose parent is missing (filtered out) is a top category", () => {
    expect(categoryOptions([CATS[2]], "ar")).toEqual([{ value: "juice", label: "عصائر" }]);
  });
});
