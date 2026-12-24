import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { inviteState, memberEntry } from "../invite-progress";
import type { InviteState } from "../invite-progress";
import { inviteStep, joinedHref, ownCompany } from "../invite/invite-steps";
import type { OpenInvite } from "../invite/invite-steps";

const open = (o: Partial<OpenInvite> = {}): OpenInvite => ({ state: "open", companyName: "c", role: "cashier", invitedEmail: "Sara@example.test", inviterName: null, expiresAt: "2027-01-01T00:00:00Z", hasAccount: false, viewer: "none", ...o });
const none = { stash: null, holds: false };
const mine = { stash: { email: "sara@example.test", signup: true }, holds: false };

describe("the step the invited person sees", () => {
  it("a visitor: a new account, or the password of the one there is", () => {
    expect(inviteStep(open(), none)).toBe("signup");
    expect(inviteStep(open({ hasAccount: true }), none)).toBe("password");
  });
  it("after «create my account»: the code; after a reload the password with it; another person's sign-up in this browser is not his", () => {
    expect(inviteStep(open(), { ...mine, holds: true })).toBe("code");
    expect(inviteStep(open(), mine)).toBe("codeAndPassword");
    expect(inviteStep(open(), { ...mine, stash: { email: "other@example.test", signup: true } })).toBe("signup");
    expect(inviteStep(open(), { ...mine, stash: { email: "sara@example.test", signup: false } })).toBe("signup");
    expect(inviteStep(open({ hasAccount: true }), mine)).toBe("password"); // confirmed on another device: he signs in
  });
  it("signed in as the invited: one button, and the password first when the e-mail's link confirmed the account", () => {
    expect(inviteStep(open({ viewer: "invited", hasAccount: true }), none)).toBe("join");
    expect(inviteStep(open({ viewer: "invited", hasAccount: true }), mine)).toBe("joinWithPassword");
    expect(inviteStep(open({ viewer: "invited", hasAccount: true }), { ...mine, holds: true })).toBe("join");
  });
  it("another account and a member, whatever this browser remembers", () => {
    expect(inviteStep(open({ viewer: "other" }), mine)).toBe("other");
    expect(inviteStep(open({ viewer: "member", companyId: "c1" }), mine)).toBe("member");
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
  const base = { expiresAt: "E", expired: false, emailStatus: "none" as const, emailAt: null, openedAt: null, signupAt: null };
  it("one state, the furthest, with its time", () => {
    expect(inviteState(base)).toEqual({ state: "unsent", at: null });
    expect(inviteState({ ...base, emailStatus: "sent", emailAt: "M" })).toEqual({ state: "sent", at: "M" });
    expect(inviteState({ ...base, emailStatus: "failed", emailAt: "M" })).toEqual({ state: "failed", at: "M" });
    expect(inviteState({ ...base, emailStatus: "failed", emailAt: "M", openedAt: "O" })).toEqual({ state: "opened", at: "O" });
    expect(inviteState({ ...base, emailStatus: "sent", emailAt: "M", openedAt: "O", signupAt: "S" })).toEqual({ state: "signup", at: "S" });
    expect(inviteState({ ...base, openedAt: "O", signupAt: "S", expired: true })).toEqual({ state: "expired", at: "E" });
  });
  it("a member: accepted and last sign-in, or not entered yet; who joined before this was kept is not called absent", () => {
    expect(memberEntry({ acceptedAt: "A", firstSeenAt: null, lastSignInAt: "L" })).toEqual({ acceptedAt: "A", notEntered: true, lastSignInAt: null });
    expect(memberEntry({ acceptedAt: "A", firstSeenAt: "F", lastSignInAt: "L" })).toEqual({ acceptedAt: "A", notEntered: false, lastSignInAt: "L" });
    expect(memberEntry({ acceptedAt: null, firstSeenAt: null, lastSignInAt: "L" })).toEqual({ acceptedAt: null, notEntered: false, lastSignInAt: "L" });
    expect(memberEntry(undefined).notEntered).toBe(false);
  });
  it("every state and every dead link has its words in both languages, and the spec's own in Arabic", () => {
    const states: InviteState[] = ["sent", "failed", "opened", "signup", "expired", "unsent"];
    for (const m of [ar, en]) for (const s of states) { expect(m.settings.members.progress[s]).toBeTruthy(); expect(m.settings.members.progressHint[s]).toBeTruthy(); }
    expect(ar.settings.members.progress).toMatchObject({ sent: "أُرسل البريد", failed: "تعذّر إرسال البريد", opened: "فتح الرابط", signup: "أنشأ حسابه وبانتظار الرمز", expired: "انتهت" });
    expect([ar.invite.signup.submit, ar.invite.code.submit, ar.invite.password.submit, ar.invite.join.submit, ar.invite.other.submit, ar.invite.enter])
      .toEqual(["أنشئ حسابي وانضم", "أكّد وانضم", "ادخل وانضم", "انضم", "بدّل الحساب", "ادخل إلى شركتك"]);
  });
});
