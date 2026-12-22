import { describe, expect, it } from "vitest";
import { byDocumentBranch, documentBranchOrder } from "../document-default";

const MAIN = "b-main", KH = "b-kh", B3 = "b-3";
// as the shell lists them: by code, the main branch last
const branches = [
  { id: B3, code: "AA", isActive: true, createdAt: "2026-12-03T10:00:00Z" },
  { id: KH, code: "KH", isActive: true, createdAt: "2026-12-02T10:00:00Z" },
  { id: MAIN, code: "MAIN", isActive: true, createdAt: "2026-12-01T09:00:00Z" },
];
const box = (id: string, branchId: string) => ({ id, branchId });
const boxes = [box("aa-1", B3), box("kh-1", KH), box("main-1", MAIN), box("kh-2", KH), box("main-2", MAIN)];
const ids = (current: string | null, rows = boxes, bs = branches) => byDocumentBranch(rows, (b) => b.branchId, bs, current).map((b) => b.id);

describe("where a new document starts (R42)", () => {
  it("all branches: the main branch first, then the others by age", () => {
    expect(documentBranchOrder(branches, null)).toEqual([MAIN, KH, B3]);
    expect(ids(null)).toEqual(["main-1", "main-2", "kh-1", "kh-2", "aa-1"]);
  });
  it("a branch chosen in the shell: its own boxes first, in their given order", () => {
    expect(ids(KH)).toEqual(["kh-1", "kh-2", "main-1", "main-2", "aa-1"]);
  });
  it("an unknown or stopped branch in the address is ignored: the main one", () => {
    expect(ids("nope")[0]).toBe("main-1");
    expect(ids(KH, boxes, branches.map((b) => (b.id === KH ? { ...b, isActive: false } : b)))).toEqual(["main-1", "main-2", "aa-1", "kh-1", "kh-2"]);
  });
  it("the document branch has none: the next branch's by the same rule, never the first by name", () => {
    expect(ids(null, [box("aa-1", B3), box("kh-1", KH)])[0]).toBe("kh-1");
  });
  it("does not reorder the list it was given; an empty list stays empty", () => {
    const rows = [...boxes];
    byDocumentBranch(rows, (b) => b.branchId, branches, null);
    expect(rows).toEqual(boxes);
    expect(ids(null, [])).toEqual([]);
  });
});
