import { describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import { fail, ok } from "@/lib/actions/result";
import { approvalPinMessage, changePinMessage } from "../components/approval-pin-model";
import { memberActError } from "../components/member-edit-model";
import { registeredRow, terminalErrorKey } from "../components/terminal-model";
import { makePlatformService } from "../service";
import type { PlatformRepo } from "../repository";

vi.mock("../repository", () => ({ platformRepo: {} }));

// nav round N4 item 7: the members / terminals wiring of the N5 / N6 server actions.

const has = (path: string) => path.split(".").reduce<unknown>((o, k) => (o && typeof o === "object" ? (o as Record<string, unknown>)[k] : undefined), ar) !== undefined;

describe("approval PIN: first set, change with the current one, clear", () => {
  it("a first set refused because a PIN exists offers the change", () => {
    expect(approvalPinMessage(fail("VALIDATION_FAILED", { errors: [{ field: "pin", code: "already_set" }] })).key).toBe("errors.already_set");
  });
  it("member_change_pin: changed, cleared, a wrong current PIN (returned, not raised) and the lock", () => {
    expect(changePinMessage(ok({ ok: true, has_pin: true }))).toEqual({ key: "changed", ok: true });
    expect(changePinMessage(ok({ ok: true, has_pin: false }))).toEqual({ key: "cleared", ok: true });
    expect(changePinMessage(ok({ ok: false, code: "INVALID_PIN" }))).toEqual({ key: "errors.wrongCurrent", ok: false });
    expect(changePinMessage(ok({ ok: false, code: "INVALID_PIN", locked_until: "2027-01-01T10:00:00Z" }))).toEqual({ key: "errors.locked", ok: false, lockedUntil: "2027-01-01T10:00:00Z" });
    expect(changePinMessage(fail("VALIDATION_FAILED", { errors: [{ field: "pin", code: "not_set" }] })).key).toBe("errors.not_set");
    expect(changePinMessage(fail("VALIDATION_FAILED", { errors: [{ field: "pin", code: "same_as_pos_pin" }] })).key).toBe("errors.same_as_pos_pin");
    expect(changePinMessage(fail("RATE_LIMITED")).key).toBe("errors.RATE_LIMITED");
    for (const k of ["changed", "cleared", "errors.wrongCurrent", "errors.locked", "errors.not_set", "errors.already_set"]) expect(has(`settings.approvalPin.${k}`), k).toBe(true);
  });
  it("my_pin_status: read, or null when it cannot be read", async () => {
    const svc = makePlatformService({ myPinStatus: vi.fn(async () => ok({ has_pos_pin: true, has_approval_pin: false, approval_pin_locked_until: null })) } as unknown as PlatformRepo);
    expect(await svc.myPinStatus("c")).toEqual({ hasPosPin: true, hasApprovalPin: false, lockedUntil: null });
    const bad = makePlatformService({ myPinStatus: vi.fn(async () => fail("NOT_A_MEMBER")) } as unknown as PlatformRepo);
    expect(await bad.myPinStatus("c")).toBeNull();
  });
  it("change sends null to clear", async () => {
    const memberChangePin = vi.fn(async () => ok({ ok: true, has_pin: false }));
    await makePlatformService({ memberChangePin } as unknown as PlatformRepo).changePin({ companyId: "c", currentPin: "1234", newPin: null });
    expect(memberChangePin).toHaveBeenCalledWith("c", "1234", null);
  });
});

describe("members: invites, reactivation, the owner's clear", () => {
  it("every refusal has its sentence", () => {
    const VF = (field: string, code: string) => fail("VALIDATION_FAILED", { errors: [{ field, code }] });
    expect(memberActError(VF("member_id", "not_invited"))).toBe("notInvited");
    expect(memberActError(VF("member_id", "not_suspended"))).toBe("notSuspended");
    expect(memberActError(VF("member_id", "self"))).toBe("self");
    expect(memberActError(fail("INSUFFICIENT_PERMISSION", { permission: "owner" }))).toBe("ownerOnly");
    expect(memberActError(fail("INSUFFICIENT_PERMISSION", { permission: "members.manage" }))).toBe("noPermission");
    expect(memberActError(fail("NOT_FOUND"))).toBe("notFound");
    // a plan limit and RATE_LIMITED keep the shared sentences (errors.limit.max_users, errors.RATE_LIMITED)
    expect(memberActError(VF("max_users", "limit"))).toBeNull();
    for (const k of ["notInvited", "notSuspended", "self", "ownerOnly", "noPermission", "notFound", "other"]) expect(has(`settings.members.act.errors.${k}`), k).toBe(true);
  });
  it("the progress of invites and members, by member (T010)", async () => {
    const svc = makePlatformService({ memberInvites: vi.fn(async () => ok({ invites: [{ member_id: "m1", expires_at: "2027-01-08T00:00:00Z", expired: false, email_status: "sent", email_at: "2027-01-01T00:00:00Z", opened_at: null, signup_at: null, confirmed_at: "2027-01-01T01:00:00Z" }],
      members: [{ member_id: "m2", accepted_at: null, first_seen_at: null, last_sign_in_at: "2027-01-02T00:00:00Z", name: "سارة" }] })) } as unknown as PlatformRepo);
    expect(await svc.memberProgress("c")).toEqual({
      invites: { m1: { expiresAt: "2027-01-08T00:00:00Z", expired: false, emailStatus: "sent", emailAt: "2027-01-01T00:00:00Z", openedAt: null, signupAt: null, confirmedAt: "2027-01-01T01:00:00Z", capped: false } },
      members: { m2: { name: "سارة", acceptedAt: null, firstSeenAt: null, lastSignInAt: "2027-01-02T00:00:00Z" } },
    });
  });
});

describe("terminals", () => {
  it("reinstate refusals: a pending device, an inactive branch, the plan", () => {
    expect(terminalErrorKey(fail("VALIDATION_FAILED", { errors: [{ field: "status", code: "pending" }] }))).toBe("statusPending");
    expect(terminalErrorKey(fail("VALIDATION_FAILED", { errors: [{ field: "branch_id", code: "inactive" }] }))).toBe("branchInactive");
    expect(terminalErrorKey(fail("VALIDATION_FAILED", { errors: [{ field: "max_terminals", code: "limit" }] }))).toBe("maxTerminals");
    expect(has("settings.terminals.errors.statusPending") && has("settings.terminals.errors.reinstateBranchInactive")).toBe(true);
  });
  it("a replayed pending registration (N5) is the same success: the device adopts it", () => {
    expect(registeredRow({ id: "t1", code: "KH1", status: "pending", replayed: true }, "b1", "")).toEqual(
      { id: "t1", code: "KH1", name: "KH1", status: "pending", branchId: "b1", lastSeenAt: null });
  });
});
