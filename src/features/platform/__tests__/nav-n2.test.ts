import { describe, expect, it } from "vitest";
import type { ActionResult } from "@/lib/actions/result";
import type { TerminalRow } from "@/types/platform";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { approvalPinMessage, asciiDigits } from "../components/approval-pin-model";
import { INVITE_ROLES, editableRoles, mayHoldAllBranches, memberPatch, memberUpdateErrorKey } from "../components/member-edit-model";
import { deviceState, registerBlockedBy, registeredRow, terminalErrorKey, tillPath, withKnown } from "../components/terminal-model";

const fail = (code: string, detail?: unknown) => ({ ok: false, code, detail }) as ActionResult<unknown>;
const ok = { ok: true, data: {}, warnings: [] } as ActionResult<unknown>;
const term = (id: string, status: TerminalRow["status"]): TerminalRow => ({ id, code: `B${id}`, name: id, status, branchId: "b", lastSeenAt: null });
const has = (cat: unknown, path: string) => path.split(".").reduce<unknown>((o, k) => (o as Record<string, unknown> | undefined)?.[k], cat) !== undefined;

describe("this device's state on «نقطة البيع»", () => {
  const all = [term("p", "pending"), term("a", "active"), term("r", "revoked"), term("x", "active")];
  it("is «not registered» when the device remembers no terminal the member can read", () => {
    expect(deviceState([], all)).toEqual({ kind: "none" });
    expect(deviceState(["gone"], all)).toEqual({ kind: "none" });
  });
  it("prefers an active terminal, then a pending one, then a revoked one, among the device's own only", () => {
    expect(deviceState(["r", "p", "a"], all)).toMatchObject({ kind: "active", terminal: { id: "a" } });
    expect(deviceState(["r", "p"], all)).toMatchObject({ kind: "pending", terminal: { id: "p" } });
    expect(deviceState(["r"], all)).toMatchObject({ kind: "revoked", terminal: { id: "r" } });
    // «x» is active but is not this device
    expect(deviceState(["p"], all)).toMatchObject({ kind: "pending" });
  });
  it("opens the till at the path it reads, with the company on the first visit", () => {
    expect(tillPath("c1", "t1")).toBe("/pos/t1?company=c1");
  });
});

describe("refusals of terminal_register / approve / revoke are sentences, never codes", () => {
  const cases: [ActionResult<unknown>, string][] = [
    [fail("VALIDATION_FAILED", { errors: [{ field: "max_terminals", code: "limit" }] }), "maxTerminals"],
    [fail("VALIDATION_FAILED", { errors: [{ field: "status", code: "revoked" }] }), "revoked"],
    [fail("VALIDATION_FAILED", { errors: [{ field: "branch_id", code: "inactive" }] }), "branchInactive"],
    [fail("VALIDATION_FAILED", { errors: [{ field: "name", code: "invalid" }] }), "nameTooLong"],
    [fail("VALIDATION_FAILED", { errors: [{ field: "fingerprint", code: "invalid" }] }), "other"],
    [fail("DUPLICATE", { field: "fingerprint" }), "duplicate"],
    [fail("DUPLICATE", { field: "code" }), "duplicateCode"],
    [fail("BRANCH_OUT_OF_SCOPE"), "BRANCH_OUT_OF_SCOPE"],
    [fail("INSUFFICIENT_PERMISSION"), "INSUFFICIENT_PERMISSION"],
    [fail("RATE_LIMITED"), "RATE_LIMITED"],
    [fail("SUBSCRIPTION_READ_ONLY"), "SUBSCRIPTION_READ_ONLY"],
    [fail("NOT_FOUND"), "NOT_FOUND"],
    [fail("UNKNOWN"), "other"],
  ];
  it.each(cases)("%j → %s, with an Arabic and an English sentence", (r, key) => {
    expect(terminalErrorKey(r)).toBe(key);
    expect(has(ar, `settings.terminals.errors.${key}`)).toBe(true);
    expect(has(en, `settings.terminals.errors.${key}`)).toBe(true);
  });
  it("says nothing for a success", () => {
    expect(terminalErrorKey(ok)).toBeNull();
  });
});

describe("the member edit dialog (member_update)", () => {
  it("offers «owner» only to an owner, or when the member already is one", () => {
    expect(editableRoles(INVITE_ROLES, false, "cashier")).not.toContain("owner");
    expect(editableRoles(INVITE_ROLES, true, "cashier")[0]).toBe("owner");
    expect(editableRoles(INVITE_ROLES, false, "owner")).toContain("owner");
  });
  it("sends «all branches» only for a role that may hold it, else a non-empty branch list, and the role only when it changed", () => {
    expect(mayHoldAllBranches("accountant")).toBe(true);
    expect(mayHoldAllBranches("cashier")).toBe(false);
    expect(memberPatch({ role: "accountant" }, { role: "accountant", allBranches: true, branchIds: ["b1"] })).toEqual({ role: undefined, allBranches: true });
    expect(memberPatch({ role: "accountant" }, { role: "cashier", allBranches: true, branchIds: ["b1", "b1"] })).toEqual({ role: "cashier", allBranches: false, branchIds: ["b1"] });
    expect(memberPatch({ role: "cashier" }, { role: "cashier", allBranches: false, branchIds: [] })).toEqual({ problem: "branchesRequired" });
  });
  const cases: [ActionResult<unknown>, string][] = [
    [fail("VALIDATION_FAILED", { errors: [{ field: "role", code: "last_owner" }] }), "lastOwner"],
    [fail("VALIDATION_FAILED", { errors: [{ field: "role", code: "invalid" }] }), "roleInvalid"],
    [fail("VALIDATION_FAILED", { errors: [{ field: "branch_ids", code: "required" }] }), "branchesRequired"],
    [fail("VALIDATION_FAILED", { errors: [{ field: "branch_ids", code: "conflict" }] }), "branchesConflict"],
    [fail("VALIDATION_FAILED", { errors: [{ field: "branch_ids", code: "invalid" }] }), "branchesInvalid"],
    [fail("VALIDATION_FAILED", { errors: [{ field: "patch", code: "invalid" }] }), "other"],
    [fail("INSUFFICIENT_PERMISSION", { permission: "owner" }), "ownerOnly"],
    [fail("INSUFFICIENT_PERMISSION"), "INSUFFICIENT_PERMISSION"],
    [fail("NOT_FOUND"), "NOT_FOUND"],
    [fail("SUBSCRIPTION_READ_ONLY"), "SUBSCRIPTION_READ_ONLY"],
    [fail("UNKNOWN"), "other"],
  ];
  it.each(cases)("maps %j → %s, with both sentences", (r, key) => {
    expect(memberUpdateErrorKey(r)).toBe(key);
    expect(has(ar, `settings.members.edit.errors.${key}`)).toBe(true);
    expect(has(en, `settings.members.edit.errors.${key}`)).toBe(true);
  });
});

describe("the approval PIN (member_set_pin)", () => {
  it("maps the answer to a sentence key, including the refusal of the member's POS PIN", () => {
    expect(approvalPinMessage(ok)).toEqual({ key: "saved", ok: true });
    expect(approvalPinMessage(fail("VALIDATION_FAILED", { errors: [{ field: "pin", code: "same_as_pos_pin" }] }))).toEqual({ key: "errors.same_as_pos_pin", ok: false });
    expect(approvalPinMessage(fail("VALIDATION_FAILED", { errors: [{ field: "pin", code: "invalid" }] }))).toEqual({ key: "errors.invalid", ok: false });
    expect(approvalPinMessage(fail("RATE_LIMITED")).key).toBe("errors.RATE_LIMITED");
    expect(approvalPinMessage(fail("UNKNOWN")).key).toBe("errors.other");
    for (const k of ["saved", "errors.same_as_pos_pin", "errors.invalid", "errors.RATE_LIMITED", "errors.SUBSCRIPTION_READ_ONLY", "errors.NOT_A_MEMBER", "errors.NOT_AUTHENTICATED", "errors.other"]) {
      expect(has(ar, `settings.approvalPin.${k}`)).toBe(true);
      expect(has(en, `settings.approvalPin.${k}`)).toBe(true);
    }
  });
  it("reads Arabic-Indic digits typed on a phone as ASCII", () => {
    expect(asciiDigits(" ١٢٣٤ ")).toBe("1234");
  });
});

describe("round 1: a registration is never lost nor doubled, and never takes another terminal's queue", () => {
  it("I-2: the answer of terminal_register is the waiting state at once, before the page's refresh brings the row", () => {
    const row = registeredRow({ id: "n1", code: "B1-3", status: "pending" }, "b", "  ");
    expect(row).toEqual({ id: "n1", code: "B1-3", name: "B1-3", status: "pending", branchId: "b", lastSeenAt: null });
    expect(registeredRow({ id: 1 }, "b", "x")).toBeNull();
    // the server's list does not have it yet: the device is pending, not «not registered»
    expect(deviceState(["n1"], withKnown([], [row!]))).toMatchObject({ kind: "pending", terminal: { id: "n1" } });
    // once the refresh lands the server's row wins (no duplicate)
    const server = { ...row!, status: "active" as const };
    expect(withKnown([server], [row!])).toEqual([server]);
  });
  it("I-3: a till database still holding unsent documents blocks registering again, naming the old terminal when readable", () => {
    const old = term("t1", "revoked");
    expect(registerBlockedBy({ terminalId: "t1", unsent: 3 }, [old])).toEqual({ terminal: old, unsent: 3 });
    expect(registerBlockedBy({ terminalId: "zz", unsent: 1 }, [old])).toEqual({ terminal: null, unsent: 1 });
    expect(registerBlockedBy({ terminalId: "t1", unsent: 0 }, [old])).toBeNull();
    expect(registerBlockedBy(null, [old])).toBeNull();
  });
  it("the sentences exist in both languages (plural count, the old terminal's code)", () => {
    for (const k of ["posEntry.blocked.named", "posEntry.blocked.unnamed", "settings.terminals.errors.networkRegister", "settings.terminals.otherDevice",
      "settings.terminals.otherDeviceSeen", "settings.terminals.thisDevice", "inventory.stock.approval.approverSetsPin", "settings.approvalPin.ownDeviceOnly"]) {
      expect(has(ar, k)).toBe(true);
      expect(has(en, k)).toBe(true);
    }
    expect(has(ar, "settings.terminals.copyLink")).toBe(false);
  });
  it("I-4: the wrong-PIN help names the approver and is a sentence, not a link to the requester's own PIN page", () => {
    const text = (ar as { inventory: { stock: { approval: { approverSetsPin: string } } } }).inventory.stock.approval.approverSetsPin;
    expect(text).toContain("{who}");
    expect(text).toContain("من حسابه");
  });
});
