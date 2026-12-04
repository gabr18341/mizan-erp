import { describe, expect, it } from "vitest";
import { BRANCH_PARAM, branchParams, currentBranchId, documentBranchId, mainBranchId, hrefWithBranch, searchWithBranch, shellBranch } from "../current-branch";

const A = "11111111-1111-4111-8111-111111111111";
const B = "22222222-2222-4222-8222-222222222222";
const C = "33333333-3333-4333-8333-333333333333";
const branches = [
  { id: A, isActive: true },
  { id: B, isActive: true },
  { id: C, isActive: false },
];

describe("branchParams: the one reader of ?branch= (accounting report filters and the shell share it)", () => {
  it("reads every non-empty value, from URLSearchParams and from a Next searchParams record", () => {
    expect(BRANCH_PARAM).toBe("branch");
    expect(branchParams(new URLSearchParams(`branch=${A}&branch=&branch=${B}`))).toEqual([A, B]);
    expect(branchParams({ branch: [A, "", B] })).toEqual([A, B]);
    expect(branchParams({ branch: A })).toEqual([A]);
    expect(branchParams({})).toEqual([]);
    expect(branchParams({ branch: "" })).toEqual([]);
  });
});

describe("currentBranchId: the shell's current branch, or null for 'none chosen' (all branches / default)", () => {
  it("is the first ?branch= value when it is an active branch the member can see", () => {
    expect(currentBranchId({ branch: B }, branches)).toBe(B);
    expect(currentBranchId(new URLSearchParams(`branch=${A}&branch=${B}`), branches)).toBe(A);
  });
  it("is null when absent, unknown to the member (another company, out of scope), inactive or malformed — never trusted", () => {
    expect(currentBranchId({}, branches)).toBeNull();
    expect(currentBranchId({ branch: "44444444-4444-4444-8444-444444444444" }, branches)).toBeNull();
    expect(currentBranchId({ branch: C }, branches)).toBeNull();
    expect(currentBranchId({ branch: "all" }, branches)).toBeNull();
    expect(currentBranchId({ branch: "x' or 1=1" }, branches)).toBeNull();
  });
});

describe("documentBranchId: a document needs ONE branch (never 'all branches')", () => {
  it("takes the current branch, else the member's first active branch, else null", () => {
    expect(documentBranchId(B, branches)).toBe(B);
    expect(documentBranchId(null, branches)).toBe(A);
    expect(documentBranchId(null, [{ id: C, isActive: false }])).toBeNull();
    expect(documentBranchId(C, branches)).toBe(A);
  });
});

describe("searchWithBranch / hrefWithBranch: the switcher writes ?branch= and keeps every other parameter", () => {
  it("sets, replaces and removes the branch, keeping the rest in order", () => {
    expect(searchWithBranch("from=2026-01-01&to=2026-12-31", A)).toBe(`from=2026-01-01&to=2026-12-31&branch=${A}`);
    expect(searchWithBranch(`branch=${A}&level=2`, B)).toBe(`level=2&branch=${B}`);
    expect(searchWithBranch(`branch=${A}&branch=${B}&level=2`, null)).toBe("level=2");
    expect(searchWithBranch("?tab=sent", A)).toBe(`tab=sent&branch=${A}`);
    expect(searchWithBranch("", null)).toBe("");
  });
  it("builds a link that carries the branch (no '?' when nothing is left)", () => {
    expect(hrefWithBranch("/c/inventory", null)).toBe("/c/inventory");
    expect(hrefWithBranch("/c/inventory", A)).toBe(`/c/inventory?branch=${A}`);
    expect(hrefWithBranch("/c/inventory/transfers?tab=incoming", A)).toBe(`/c/inventory/transfers?tab=incoming&branch=${A}`);
    expect(hrefWithBranch(`/c/x?branch=${B}`, null)).toBe("/c/x");
  });
});

describe("shellBranch: the ONE rule the shell's switcher and the inventory reports share (I1; accounting reads are unchanged)", () => {
  const active = branches.filter((b) => b.isActive);
  it("a chosen branch is that branch for everyone", () => {
    expect(shellBranch({ branch: B }, { allBranches: false, branches })).toEqual({ current: B, shown: B, scope: "branch", allOption: "mine" });
    expect(shellBranch({ branch: B }, { allBranches: true, branches })).toEqual({ current: B, shown: B, scope: "branch", allOption: "company" });
  });
  it("no parameter: an all-branch member reads the whole company", () => {
    expect(shellBranch({}, { allBranches: true, branches })).toEqual({ current: null, shown: "all", scope: "company", allOption: "company" });
  });
  it("no parameter: a member limited to several branches reads all HIS branches (as the accounting reports do), never his first one", () => {
    expect(shellBranch({}, { allBranches: false, branches: active })).toEqual({ current: null, shown: "all", scope: "mine", allOption: "mine" });
  });
  it("no parameter: a member limited to ONE active branch reads that branch, and there is no «all» to offer", () => {
    expect(shellBranch({}, { allBranches: false, branches: [{ id: B, isActive: true }, { id: C, isActive: false }] })).toEqual({ current: null, shown: B, scope: "branch", allOption: null });
  });
  it("an unknown or inactive ?branch= is ignored and reads as no parameter", () => {
    expect(shellBranch({ branch: C }, { allBranches: false, branches: active })).toEqual({ current: null, shown: "all", scope: "mine", allOption: "mine" });
  });
  it("N-4: a limited member with no active branch: the switcher's value always has its option («كل فروعك»)", () => {
    const b = shellBranch({}, { allBranches: false, branches: [{ id: C, isActive: false }] });
    expect(b.shown).toBe("all");
    expect(b.allOption).toBe("mine");
  });
});

describe("the main branch (O36): no flag, the oldest active branch the member can see", () => {
  const KH = { id: A, code: "KH", isActive: true, createdAt: "2026-12-02T10:00:00Z" };
  const MAIN = { id: B, code: "MAIN", isActive: true, createdAt: "2026-12-01T09:00:00Z" };
  it("all branches: the oldest, whatever the code order (KH sorts before MAIN)", () => {
    expect(mainBranchId([KH, MAIN])).toBe(B);
    expect(documentBranchId(null, [KH, MAIN])).toBe(B);
  });
  it("a specific branch in the shell is kept, even when it is not the main one", () => {
    expect(documentBranchId(A, [KH, MAIN])).toBe(A);
  });
  it("a member without the main branch: the oldest of his own", () => {
    expect(documentBranchId(null, [KH])).toBe(A);
    const KH2 = { id: C, code: "AA", isActive: true, createdAt: "2026-12-03T10:00:00Z" };
    expect(documentBranchId(null, [KH2, KH])).toBe(A);
  });
  it("the main branch stopped: the next by the same rule; a stopped current branch is not taken", () => {
    expect(documentBranchId(null, [KH, { ...MAIN, isActive: false }])).toBe(A);
    expect(documentBranchId(B, [KH, { ...MAIN, isActive: false }])).toBe(A);
    expect(mainBranchId([{ ...MAIN, isActive: false }])).toBeNull();
  });
  it("same creation time: by code; no creation time known: dated ones first, then by code", () => {
    const t = "2026-12-01T09:00:00Z";
    expect(mainBranchId([{ id: A, code: "KH", isActive: true, createdAt: t }, { id: B, code: "AB", isActive: true, createdAt: t }])).toBe(B);
    expect(mainBranchId([{ id: A, code: "A", isActive: true }, { id: B, code: "Z", isActive: true, createdAt: t }])).toBe(B);
    expect(mainBranchId([{ id: A, code: "Z", isActive: true }, { id: B, code: "A", isActive: true }])).toBe(B);
  });
});
