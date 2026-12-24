import { describe, expect, it } from "vitest";
import { mailedLinkOrigin } from "@/lib/app-origin";
import { inviteUrl, oldInviteTarget, tokenFromHash } from "../invite-link";

const T = "Ab-_3".repeat(8) + "xyz";

describe("the invitation's link", () => {
  it("the token stands after «#» only", () => {
    const u = new URL(inviteUrl("https://app.example", T));
    expect([u.pathname, u.search, u.hash]).toEqual(["/invite", "", `#t=${T}`]);
    expect(tokenFromHash(u.hash)).toBe(T);
  });
  it("what a chat adds after it is ignored; a cut one is «wrong», none at all is null", () => {
    for (const tail of [".", ")", "%20", " ", "&x=1"]) expect(tokenFromHash(`#t=${T}${tail}`), tail).toBe(T);
    for (const bad of ["#t=", `#t=${T.slice(1)}`, `#t=${T}A`, "#t=<b>"]) expect(tokenFromHash(bad), bad).toBe("");
    for (const none of ["", "#", "#x=1", "#xt=1"]) expect(tokenFromHash(none), none).toBeNull();
  });
  it("a link of the earlier shape moves behind «#»; a wrong one is not repeated; other pages are left alone", () => {
    expect(oldInviteTarget(`/invite/${T}`)).toBe(`/invite#t=${T}`);
    expect(oldInviteTarget(`/invite/${T}/`)).toBe(`/invite#t=${T}`);
    for (const p of ["/invite/x", "/invite/a/b", "/invite/%22"]) expect(oldInviteTarget(p), p).toBe("/invite#t=");
    for (const p of ["/invite", "/invited", "/login"]) expect(oldInviteTarget(p), p).toBeNull();
  });
});

describe("the host of a link that leaves in an e-mail", () => {
  it("the app's own, whatever the request says; this machine and this very preview are kept", () => {
    for (const o of [null, "", "not a url", "https://evil.example", "https://app.mizan-erp-sd.com.evil.example"]) expect(mailedLinkOrigin(o, {}), String(o)).toBe("https://app.mizan-erp-sd.com");
    expect(mailedLinkOrigin("http://localhost:3100", {})).toBe("http://localhost:3100");
    const preview = { VERCEL_ENV: "preview", VERCEL_URL: "mizan-abc.vercel.app" };
    expect(mailedLinkOrigin("https://mizan-abc.vercel.app", preview)).toBe("https://mizan-abc.vercel.app");
    expect(mailedLinkOrigin("https://other.vercel.app", preview)).toBe("https://app.mizan-erp-sd.com");
    expect(mailedLinkOrigin("https://mizan-abc.vercel.app", { ...preview, VERCEL_ENV: "production" })).toBe("https://app.mizan-erp-sd.com");
  });
});
