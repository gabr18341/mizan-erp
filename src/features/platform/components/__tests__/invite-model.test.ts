import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { inviteLoginHref, invitePath, inviteSignupHref, isNoOpenInvite } from "../invite-model";

describe("invite page rules", () => {
  it("sign-in and sign-up come back to the same invite (the token stays in `next` only)", () => {
    expect(invitePath("abc_-1")).toBe("/invite/abc_-1");
    expect(inviteLoginHref("abc_-1")).toBe("/login?next=%2Finvite%2Fabc_-1");
    expect(inviteSignupHref("abc_-1")).toBe("/signup?next=%2Finvite%2Fabc_-1");
  });

  it("NOT_FOUND (unknown, expired, used or another account's invite) gets the invite's own message; other codes keep the generic one", () => {
    expect(isNoOpenInvite("NOT_FOUND")).toBe(true);
    expect(isNoOpenInvite("DUPLICATE")).toBe(false);
    expect(isNoOpenInvite(undefined)).toBe(false);
  });

  it("the refusal names the wrong-account cause and the page can show the signed-in email", () => {
    expect(ar.invite.invalid).toMatch(/البريد الذي وصلته عليه الدعوة/);
    expect(en.invite.invalid).toMatch(/email the invitation was sent to/);
    expect(ar.invite.signedInAs).toContain("{email}");
    expect(en.invite.signedInAs).toContain("{email}");
    expect(ar.invite.switchAccount).toBeTruthy();
    expect(en.invite.switchAccount).toBeTruthy();
  });
});
