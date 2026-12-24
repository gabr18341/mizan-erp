import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { inviteState, memberEntry } from "../invite-progress";
import type { InviteState } from "../invite-progress";
import { inviteStep, joinedHref, ownCompany } from "../invite/invite-steps";
import type { OpenInvite } from "../invite/invite-steps";

const open = (o: Partial<OpenInvite> = {}): OpenInvite => ({ state: "open", companyName: "c", role: "cashier", invitedEmail: "Sara@example.test", inviterName: null, expiresAt: "2027-01-01T00:00:00Z", hasAccount: false, viewer: "none", ...o });
const none = { codeSent: false, holds: false };
const asked = { codeSent: true, holds: false };

describe("the step the invited person sees", () => {
  it("a visitor: a new account, or the password of the one there is", () => {
    expect(inviteStep(open(), none)).toBe("signup");
    expect(inviteStep(open({ hasAccount: true }), none)).toBe("password");
  });
  it("after «create my account»: the code; after a reload the name and the password with it", () => {
    expect(inviteStep(open(), { codeSent: true, holds: true })).toBe("code");
    expect(inviteStep(open(), asked)).toBe("codeAndPassword");
    expect(inviteStep(open({ hasAccount: true }), asked)).toBe("password"); // finished on another device: he signs in
  });
  it("signed in as the invited: one button; a password first when the account has none and this page does not hold the one he typed", () => {
    expect(inviteStep(open({ viewer: "invited", hasAccount: true, hasPassword: true }), none)).toBe("join");
    expect(inviteStep(open({ viewer: "invited", hasPassword: true }), asked)).toBe("join");
    expect(inviteStep(open({ viewer: "invited", hasPassword: false }), none)).toBe("joinWithPassword");
    expect(inviteStep(open({ viewer: "invited", hasPassword: false }), { codeSent: true, holds: true })).toBe("join");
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
  const base = { expiresAt: "E", expired: false, emailStatus: "none" as const, emailAt: null, openedAt: null, signupAt: null, confirmedAt: null };
  it("one state, the furthest, with its time", () => {
    expect(inviteState(base)).toEqual({ state: "unsent", at: null });
    expect(inviteState({ ...base, emailStatus: "sent", emailAt: "M" })).toEqual({ state: "sent", at: "M" });
    expect(inviteState({ ...base, emailStatus: "failed", emailAt: "M" })).toEqual({ state: "failed", at: "M" });
    expect(inviteState({ ...base, emailStatus: "failed", emailAt: "M", openedAt: "O" })).toEqual({ state: "opened", at: "O" });
    expect(inviteState({ ...base, emailStatus: "sent", emailAt: "M", openedAt: "O", signupAt: "S" })).toEqual({ state: "signup", at: "S" });
    // confirmed: the sign-up is over in the database, the progress does not fall back to «opened»
    expect(inviteState({ ...base, emailStatus: "sent", emailAt: "M", openedAt: "O", confirmedAt: "C" })).toEqual({ state: "confirmed", at: "C" });
    expect(inviteState({ ...base, openedAt: "O", signupAt: "S", expired: true })).toEqual({ state: "expired", at: "E" });
  });
  it("a member: accepted and last sign-in, or not entered yet; who joined before this was kept is not called absent", () => {
    expect(memberEntry({ name: null, acceptedAt: "A", firstSeenAt: null, lastSignInAt: "L" })).toEqual({ acceptedAt: "A", notEntered: true, lastSignInAt: null });
    expect(memberEntry({ name: null, acceptedAt: "A", firstSeenAt: "F", lastSignInAt: "L" })).toEqual({ acceptedAt: "A", notEntered: false, lastSignInAt: "L" });
    expect(memberEntry({ name: null, acceptedAt: null, firstSeenAt: null, lastSignInAt: "L" })).toEqual({ acceptedAt: null, notEntered: false, lastSignInAt: "L" });
    expect(memberEntry(undefined).notEntered).toBe(false);
  });
  it("every state and every dead link has its words in both languages, and the spec's own in Arabic", () => {
    const states: InviteState[] = ["sent", "failed", "opened", "signup", "confirmed", "expired", "unsent"];
    for (const m of [ar, en]) for (const s of states) { expect(m.settings.members.progress[s]).toBeTruthy(); expect(m.settings.members.progressHint[s]).toBeTruthy(); }
    expect(ar.settings.members.progress).toMatchObject({ sent: "أُرسل البريد", failed: "تعذّر إرسال البريد", opened: "فتح الرابط", signup: "أنشأ حسابه وبانتظار الرمز", expired: "انتهت" });
    expect([ar.invite.signup.submit, ar.invite.code.submit, ar.invite.password.submit, ar.invite.join.submit, ar.invite.other.submit, ar.invite.enter])
      .toEqual(["أنشئ حسابي وانضم", "أكّد وانضم", "ادخل وانضم", "انضم", "بدّل الحساب", "ادخل إلى شركتك"]);
  });
});
