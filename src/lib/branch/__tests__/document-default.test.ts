import { describe, expect, it } from "vitest";
import { AT_PARAM, searchWithBranch, switchBranch } from "../current-branch";
import { byDocumentBranch, documentPlace, startBranchId } from "../document-default";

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
    expect(ids(null)).toEqual(["main-1", "main-2", "kh-1", "kh-2", "aa-1"]);
  });
  it("a branch chosen in the shell: its own boxes first, in their given order", () => {
    expect(ids(KH)).toEqual(["kh-1", "kh-2", "main-1", "main-2", "aa-1"]);
  });
  it("an unknown or stopped branch in the address is ignored: the main one", () => {
    expect(ids("nope")[0]).toBe("main-1");
    expect(ids(KH, boxes, branches.map((b) => (b.id === KH ? { ...b, isActive: false } : b)))).toEqual(["main-1", "main-2", "aa-1", "kh-1", "kh-2"]);
  });
  it("the document branch has none: the list still offers the others, by age (what the form starts on is DocumentPlace's)", () => {
    expect(ids(null, [box("aa-1", B3), box("kh-1", KH)])[0]).toBe("kh-1");
  });
  it("does not reorder the list it was given; an empty list stays empty", () => {
    const rows = [...boxes];
    byDocumentBranch(rows, (b) => b.branchId, branches, null);
    expect(rows).toEqual(boxes);
    expect(ids(null, [])).toEqual([]);
  });
  it("the place of a new document: its branch (never another when it has nothing) and every branch's name in the reader's language", () => {
    const named = branches.map((b) => ({ ...b, nameAr: `فرع ${b.code}`, nameEn: b.code === "KH" ? "Khartoum" : null }));
    expect(documentPlace(named, null, "ar")).toEqual({ branchId: MAIN, shell: MAIN, names: { [B3]: "فرع AA", [KH]: "فرع KH", [MAIN]: "فرع MAIN" } });
    expect(documentPlace(named, KH, "en")).toMatchObject({ branchId: KH, names: { [KH]: "Khartoum", [MAIN]: "فرع MAIN" } });
  });
  it("a form opened from a document starts in that document's branch, else the shell's; an unknown one is ignored", () => {
    expect(startBranchId({ [AT_PARAM]: KH, branch: B3 }, branches)).toBe(KH);
    expect(startBranchId({ branch: B3 }, branches)).toBe(B3);
    expect(startBranchId({ [AT_PARAM]: "nope", branch: B3 }, branches)).toBe(B3);
    expect(startBranchId({}, branches)).toBeNull();
  });
  it("a document of another branch than the shell's: the place is the document's, the branch left unnamed is the shell's", () => {
    const named = branches.map((b) => ({ ...b, nameAr: b.code }));
    expect(documentPlace(named, KH, "ar", B3)).toMatchObject({ branchId: KH, shell: B3 });
    expect(documentPlace(named, KH, "ar", null)).toMatchObject({ branchId: KH, shell: MAIN });
  });
  it("another branch chosen in the shell ends the place a document gave the page; a link that gives one keeps it", () => {
    expect(switchBranch(`supplier=s&at=${KH}&branch=${B3}`, MAIN)).toBe(`supplier=s&branch=${MAIN}`);
    expect(switchBranch(`at=${KH}`, null)).toBe("");
    expect(searchWithBranch(`supplier=s&at=${KH}`, B3)).toBe(`supplier=s&at=${KH}&branch=${B3}`);
  });
});
