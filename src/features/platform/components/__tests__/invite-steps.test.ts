import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { inviteState, memberEntry } from "../invite-progress";
import type { InviteState } from "../invite-progress";
import { inviteStep, joinedHref, ownCompany, stillAsked } from "../invite/invite-steps";
import type { OpenInvite } from "../invite/invite-steps";

const open = (o: Partial<OpenInvite> = {}): OpenInvite => ({ state: "open", companyName: "c", role: "cashier", invitedEmail: "Sara@example.test", inviterName: null, expiresAt: "2027-01-01T00:00:00Z", viewer: "none", ...o });
const none = { codeSent: false };
const asked = { codeSent: true };

describe("the step the invited person sees", () => {
  it("everybody begins alike: «send me the code»; after it, and after a reload, the code", () => {
    expect(inviteStep(open(), none)).toBe("send");
    expect(inviteStep(open(), asked)).toBe("code");
  });
  it("signed in as the invited by his password, or by a code of before the invitation: the code all the same", () => {
    expect(inviteStep(open({ viewer: "invited", hasPassword: true, proved: false }), none)).toBe("send");
    expect(inviteStep(open({ viewer: "invited", hasPassword: true, proved: false }), asked)).toBe("code");
  });
  it("the mailbox is proved: a new password for an account that has one; his name and a first one for an account that has none", () => {
    expect(inviteStep(open({ viewer: "invited", hasPassword: true, proved: true }), asked)).toBe("password");
    expect(inviteStep(open({ viewer: "invited", hasPassword: false, proved: true }), asked)).toBe("details");
  });
  it("the password was set after that proof (a try that stopped half way): only the door is left; without the proof it says nothing", () => {
    expect(inviteStep(open({ viewer: "invited", hasPassword: true, proved: true, passwordFresh: true }), none)).toBe("ready");
    expect(inviteStep(open({ viewer: "invited", hasPassword: true, proved: false, passwordFresh: true }), none)).toBe("send");
  });
  it("what a door still asks for, by its own refusal", () => {
    const refusal = (field: string, code: string) => stillAsked({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field, code }] } });
    expect([refusal("mailbox", "unproved"), refusal("password", "unchanged"), refusal("session", "others"), refusal("password", "too_small")]).toEqual(["code", "password", "others", null]);
    expect([stillAsked(undefined), stillAsked({ ok: true, data: 1, warnings: [] }), stillAsked({ ok: false, code: "NOT_FOUND" })]).toEqual([null, null, null]);
  });
  it("another account and a member, whatever this browser remembers", () => {
    expect(inviteStep(open({ viewer: "other" }), asked)).toBe("other");
    expect(inviteStep(open({ viewer: "member", companyId: "c1" }), asked)).toBe("member");
  });
  it("where he lands", () => {
    expect(joinedHref({ company_id: "c1", branch_id: "b1" })).toBe("/c1?branch=b1");
    expect(joinedHref({ company_id: "c1", branch_id: null })).toBe("/c1");
    expect(ownCompany({ state: "accepted", companyName: "c", companyId: "c1" })).toBe("c1");
    expect(ownCompany({ state: "accepted", companyName: "c" })).toBeNull();
    expect(ownCompany({ state: "replaced", companyName: "c" })).toBeNull();
  });
});

describe("how far he got, for the inviter", () => {
  const base = { expiresAt: "E", expired: false, emailStatus: "none" as const, emailAt: null, openedAt: null, codeAt: null, provedAt: null, capped: false };
  it("one state, the furthest, with its time", () => {
    expect(inviteState(base)).toEqual({ state: "unsent", at: null });
    expect(inviteState({ ...base, emailStatus: "sent", emailAt: "M" })).toEqual({ state: "sent", at: "M" });
    expect(inviteState({ ...base, emailStatus: "failed", emailAt: "M" })).toEqual({ state: "failed", at: "M" });
    expect(inviteState({ ...base, emailStatus: "failed", emailAt: "M", openedAt: "O" })).toEqual({ state: "opened", at: "O" });
    expect(inviteState({ ...base, emailStatus: "sent", emailAt: "M", openedAt: "O", codeAt: "S" })).toEqual({ state: "signup", at: "S" });
    // confirmed: the sign-up is over in the database, the progress does not fall back to «opened»
    expect(inviteState({ ...base, emailStatus: "sent", emailAt: "M", openedAt: "O", provedAt: "C" })).toEqual({ state: "confirmed", at: "C" });
    expect(inviteState({ ...base, openedAt: "O", codeAt: "S", expired: true })).toEqual({ state: "expired", at: "E" });
  });
  it("the address had its messages of the day: said, and no advice to send again", () => {
    expect(inviteState({ ...base, capped: true })).toEqual({ state: "capped", at: null });
    expect(inviteState({ ...base, capped: true, openedAt: "O" }).state).toBe("opened");
    // the last e-mail of the day went: it is said as sent, and «resend», which would be refused, is not advised; nor after one that failed
    expect(inviteState({ ...base, capped: true, emailStatus: "sent", emailAt: "M" })).toEqual({ state: "sentCapped", at: "M" });
    expect(inviteState({ ...base, capped: true, emailStatus: "failed", emailAt: "M" })).toEqual({ state: "capped", at: null });
    expect(ar.settings.members.progressHint.sentCapped).not.toContain("أعد الإرسال");
    expect(ar.settings.members.progressHint.capped).not.toContain("أعد الإرسال");
  });
  it("a member: accepted and last sign-in, or not entered yet; who joined before this was kept is not called absent", () => {
    expect(memberEntry({ name: null, acceptedAt: "A", firstSeenAt: null, lastSignInAt: "L" })).toEqual({ acceptedAt: "A", notEntered: true, lastSignInAt: null });
    expect(memberEntry({ name: null, acceptedAt: "A", firstSeenAt: "F", lastSignInAt: "L" })).toEqual({ acceptedAt: "A", notEntered: false, lastSignInAt: "L" });
    expect(memberEntry({ name: null, acceptedAt: null, firstSeenAt: null, lastSignInAt: "L" })).toEqual({ acceptedAt: null, notEntered: false, lastSignInAt: "L" });
    expect(memberEntry(undefined).notEntered).toBe(false);
  });
  it("every state and every dead link has its words in both languages, and the spec's own in Arabic", () => {
    const states: InviteState[] = ["sent", "failed", "opened", "signup", "confirmed", "expired", "unsent", "capped", "sentCapped"];
    for (const m of [ar, en]) for (const s of states) { expect(m.settings.members.progress[s === "sentCapped" ? "sent" : s]).toBeTruthy(); expect(m.settings.members.progressHint[s]).toBeTruthy(); }
    expect(ar.settings.members.progress).toMatchObject({ sent: "أُرسل البريد", failed: "تعذّر إرسال البريد", opened: "فتح الرابط", signup: "طلب الرمز", expired: "انتهت" });
    expect([ar.invite.send.submit, ar.invite.code.submit, ar.invite.join.submit, ar.invite.other.submit, ar.invite.enter])
      .toEqual(["أرسل لي الرمز", "أكّد الرمز", "انضم", "بدّل الحساب", "ادخل إلى شركتك"]);
  });
});
