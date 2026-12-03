import { describe, expect, it } from "vitest";
import { flattenTree, subtreeIds } from "../category-tree";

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
