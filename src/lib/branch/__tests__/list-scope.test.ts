import { describe, expect, it } from "vitest";
import { switchBranch } from "../current-branch";
import { branchScope } from "../list-scope";

const [A, B] = [{ id: "a", isActive: true, nameAr: "أ", nameEn: "A" }, { id: "b", isActive: true, nameAr: "ب", nameEn: null }];
const owner = { allBranches: true, branches: [A, B] };

describe("branchScope: what a narrowed list says of itself", () => {
  it("nothing when no branch is chosen, when it is unknown or stopped, or when he sees one branch only", () => {
    expect(branchScope(owner, {}, "/c/x")).toBeNull();
    expect(branchScope(owner, { branch: "zzz" }, "/c/x")).toBeNull();
    expect(branchScope({ ...owner, branches: [A, { ...B, isActive: false }] }, { branch: "b" }, "/c/x")).toBeNull();
    expect(branchScope({ allBranches: true, branches: [A] }, { branch: "a" }, "/c/x")).toBeNull();
    expect(branchScope({ allBranches: false, branches: [A] }, { branch: "a" }, "/c/x")).toBeNull();
  });
  it("one open branch beside a stopped one: the stopped one's documents are left out, so it says so", () => {
    expect(branchScope({ ...owner, branches: [A, { ...B, isActive: false }] }, { branch: "a" }, "/c/x")).toMatchObject({ branchId: "a", every: "company" });
  });
  it("the way to all of them keeps the other filters, and leaves the place in the list and the branch's own filter", () => {
    expect(branchScope(owner, { branch: "b", tab: "drafts", q: "سكر أبيض", x: ["1", "2"] }, "/c/x")!.allHref).toBe(`/c/x?${new URLSearchParams([["tab", "drafts"], ["q", "سكر أبيض"], ["x", "1"], ["x", "2"]])}`);
    expect(branchScope(owner, { branch: "b", before: "2026-12-01|Q-1", before_id: "1", at: "a", warehouse: "w" }, "/c/x", ["warehouse"])!.allHref).toBe("/c/x");
  });
  it("a member limited to some branches is offered all HIS branches", () => {
    expect(branchScope({ allBranches: false, branches: [A, B] }, { branch: "b" }, "/c/x")).toMatchObject({ every: "mine", nameAr: "ب" });
  });
});

describe("the shell's switcher starts another branch's list from its newest", () => {
  it("drops the place in the list, and nothing else", () => {
    expect(switchBranch("branch=a&status=sent&before=2026-12-01%7CQ-9", "b")).toBe("status=sent&branch=b");
    expect(switchBranch("branch=a&before=t&before_id=i", null)).toBe("");
    // the audit log's own cursor is not a branch's list
    expect(switchBranch("before_at=t&before_id=4", "b")).toBe("before_at=t&before_id=4&branch=b");
  });
});
