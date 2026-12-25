import { afterEach, describe, expect, it, vi } from "vitest";
import { fail, ok } from "@/lib/actions/result";
import type { PlatformRepo } from "../repository";
import { makePlatformService } from "../service";

const token = "Ab3".repeat(14) + "x";
const issued = { member_id: "m1", invite_token: token, expires_at: "2026-12-31T09:00:00Z" };
const facts = { email: "sara@example.test", role: "cashier", companyName: "شركة النيل", lang: "ar" as const, inviterName: "أحمد" };
const repo = (over: object = {}) => ({ inviteMailFacts: vi.fn(async () => facts), memberInviteMailClaim: vi.fn(async () => ok({ send: true })), memberInviteMailMark: vi.fn(async () => ok(null)), ...over });
const svc = (r: object, send: unknown = vi.fn(async () => ({ sent: true })), canMail = () => true) => makePlatformService(r as unknown as PlatformRepo, send as never, canMail);
afterEach(() => vi.restoreAllMocks());

describe("the e-mail of an invitation (T010)", () => {
  it("goes to the invited address under one key per issued link, and its outcome is kept", async () => {
    const r = repo();
    const send = vi.fn(async (m: { to: string[]; idempotencyKey: string; html: string; ref: object }) => ({ sent: m.to.length > 0 }));
    expect(await svc(r, send).mailInvite("c1", issued, "https://evil.example")).toEqual({ sent: true, capped: false });
    const mail = send.mock.calls[0][0];
    expect(mail.to).toEqual(["sara@example.test"]);
    expect(mail.idempotencyKey).toBe(`member-invite/m1/${Date.parse(issued.expires_at)}`);
    expect(mail.html).toContain(`https://app.mizan-erp-sd.com/invite#t=${token}`); // never the host the request named
    expect(JSON.stringify([mail.idempotencyKey, mail.ref])).not.toContain(token);
    expect(r.memberInviteMailMark).toHaveBeenCalledWith("c1", "m1", issued.expires_at, true);
  });
  it("a refusal is kept as «failed»; whatever breaks, the invitation is not failed and no secret is logged", async () => {
    const r = repo();
    expect(await svc(r, vi.fn(async () => ({ sent: false, reason: "http_500" }))).mailInvite("c1", issued, null)).toEqual({ sent: false, capped: false });
    expect(r.memberInviteMailMark).toHaveBeenCalledWith("c1", "m1", issued.expires_at, false);
    const log = vi.spyOn(console, "error").mockImplementation(() => {});
    expect(await svc(repo({ inviteMailFacts: vi.fn(async () => { throw new Error(token); }) })).mailInvite("c1", issued, null)).toEqual({ sent: false, capped: false });
    expect(JSON.stringify(log.mock.calls)).not.toContain(token);
    expect(await svc(repo({ inviteMailFacts: vi.fn(async () => null) })).mailInvite("c1", issued, null)).toEqual({ sent: false, capped: false });
  });
  it("it is counted BEFORE it is sent; what is not granted is not sent, and nothing is claimed where no e-mail can leave", async () => {
    const order: string[] = [];
    const send = vi.fn(async () => { order.push("send"); return { sent: true }; });
    await svc(repo({ memberInviteMailClaim: vi.fn(async () => { order.push("claim"); return ok({ send: true }); }) }), send).mailInvite("c1", issued, null);
    expect(order).toEqual(["claim", "send"]);
    for (const [answer, capped] of [[ok({ send: false, capped: true }), true], [ok({ send: false, capped: false }), false], [fail("VALIDATION_FAILED"), false], [ok(null), false]] as const) {
      const none = vi.fn();
      const r = repo({ memberInviteMailClaim: vi.fn(async () => answer) });
      expect(await svc(r, none).mailInvite("c1", issued, null)).toEqual({ sent: false, capped });
      expect(none).not.toHaveBeenCalled();
      expect(r.memberInviteMailMark).not.toHaveBeenCalled();
    }
    const r = repo();
    expect(await svc(r, vi.fn(async () => ({ sent: false, reason: "not_configured" })), () => false).mailInvite("c1", issued, null)).toEqual({ sent: false, capped: false });
    expect(r.memberInviteMailClaim).not.toHaveBeenCalled();
    expect(r.memberInviteMailMark).toHaveBeenCalledWith("c1", "m1", issued.expires_at, false);
  });
});

describe("a session that was closed elsewhere (T010)", () => {
  const closed = fail("NOT_AUTHENTICATED", { reason: "session_closed", where: "action", next: "/invite" });
  it("a link is read as any visitor reads it, once what is left of the session is gone; an ordinary refusal forgets nothing", async () => {
    const memberInvitePreview = vi.fn().mockResolvedValueOnce(closed).mockResolvedValue(ok({ state: "replaced", company_name: "c" }));
    const forgetSession = vi.fn(async () => undefined);
    const r = { memberInvitePreview, forgetSession, currentAccount: vi.fn(async () => ({ id: "u", email: "a@example.com" })) };
    expect(await svc(r).previewInvite({ token })).toMatchObject({ ok: true, data: { account: null, preview: { state: "replaced" } } });
    expect(forgetSession).toHaveBeenCalledTimes(1);
    expect(memberInvitePreview).toHaveBeenCalledTimes(2);
    const other = { ...r, memberInvitePreview: vi.fn(async () => fail("NOT_AUTHENTICATED")), forgetSession: vi.fn() };
    expect(await svc(other).previewInvite({ token })).toMatchObject({ ok: false });
    expect(other.forgetSession).not.toHaveBeenCalled();
  });
  it("the sign-in page sends who is signed in on, and one whose session is closed by the way that clears it", async () => {
    expect(await svc({ sessionClosed: vi.fn(async () => false) }).goOn("/c1/sales")).toBe("/c1/sales");
    expect(await svc({ sessionClosed: vi.fn(async () => true) }).goOn("/c1/sales")).toBe("/auth/closed?next=%2Fc1%2Fsales");
  });
});

describe("what a link says (member_invite_preview)", () => {
  const read = async (data: unknown, account: object | null = null) => svc({ memberInvitePreview: vi.fn(async () => ok(data)), currentAccount: vi.fn(async () => account) }).previewInvite({ token });
  it("an open one, with the account of this browser", async () => {
    expect(await read({ state: "open", company_name: "c", role: "cashier", invited_email: "a@example.com", inviter_name: "", expires_at: "E", viewer: "other" }, { id: "u", email: "b@example.com" }))
      .toMatchObject({ ok: true, data: { account: "b@example.com", preview: { state: "open", companyName: "c", role: "cashier", invitedEmail: "a@example.com", inviterName: null, expiresAt: "E", viewer: "other" } } });
  });
  it("a dead one, a member's own company, and anything unexpected", async () => {
    expect(await read({ state: "replaced", company_name: "c" })).toMatchObject({ data: { preview: { state: "replaced", companyName: "c" }, account: null } });
    expect(await read({ state: "accepted", company_name: "c", viewer: "member", company_id: "c1" })).toMatchObject({ data: { preview: { state: "accepted", companyId: "c1" } } });
    for (const odd of [null, {}, { state: "x" }, []]) expect(await read(odd)).toMatchObject({ data: { preview: { state: "unknown" } } });
  });
  it("a refusal is passed on", async () => {
    expect(await svc({ memberInvitePreview: vi.fn(async () => fail("RATE_LIMITED")), currentAccount: vi.fn(async () => null) }).previewInvite({ token })).toMatchObject({ ok: false, code: "RATE_LIMITED" });
  });
});

describe("the invitations of one's own e-mail (my_invitations)", () => {
  const row = { member_id: "m1", company_name: "c", role: "cashier", invited_email: "a@example.com", inviter_name: "", inviter_email: "o@example.com", proved: true, expires_at: "E" };
  const with_ = (answer: object) => svc({ myInvitations: vi.fn(async () => answer), currentUserId: vi.fn(async () => "u"), platformAdminProbe: vi.fn(async () => fail("INSUFFICIENT_PERMISSION")), myCompanies: vi.fn(async () => [{ id: "c9" }]) });
  it("in the app's names; a refusal is passed on", async () => {
    expect(await with_(ok({ invitations: [row], has_password: false, name: "سارة" })).myInvitations())
      .toMatchObject({ ok: true, data: { hasPassword: false, passwordDropped: false, name: "سارة", invitations: [{ memberId: "m1", companyName: "c", role: "cashier", invitedEmail: "a@example.com", inviterName: null, inviterEmail: "o@example.com", proved: true, expiresAt: "E" }] } });
    const asked = vi.fn();
    expect(await svc({ currentUserId: vi.fn(async () => null), myInvitations: asked }).myInvitations()).toMatchObject({ ok: false, code: "NOT_AUTHENTICATED" });
    expect(asked).not.toHaveBeenCalled(); // a signed-out visitor of /invite, also when the server does not answer
    expect(await with_(fail("MFA_REQUIRED")).myInvitations()).toMatchObject({ ok: false, code: "MFA_REQUIRED" });
  });
  it("the invited person himself is told of his password and name; nobody else is", async () => {
    const open = { state: "open", company_name: "c", role: "cashier", invited_email: "a@example.com", expires_at: "E", viewer: "invited" };
    const read = async (d: object) => svc({ memberInvitePreview: vi.fn(async () => ok(d)), currentAccount: vi.fn(async () => null) }).previewInvite({ token });
    expect(await read({ ...open, has_password: false, name: "سارة", proved: true, password_fresh: true })).toMatchObject({ data: { preview: { hasPassword: false, name: "سارة", proved: true, passwordFresh: true } } });
    expect(JSON.stringify(await read({ ...open, viewer: "none" }))).not.toContain("hasPassword");
  });
});
