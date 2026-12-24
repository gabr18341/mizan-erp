import { describe, expect, it, vi } from "vitest";
import { sendMail } from "../resend";

const env = { RESEND_API_KEY: "re_test_key", MIZAN_MAIL_FROM: "Mizan <noreply@mizan.test>" };
const mail = { to: ["sara@example.test"], subject: "دعوة", html: "<p>secret-link</p>", text: "secret-link", idempotencyKey: "member-invite/m1/1", what: "invitation email", ref: { member: "m1" } };
const ok = () => vi.fn().mockResolvedValue(new Response("{}", { status: 200 }));

describe("the app's mailer", () => {
  it("one POST to Resend, the key only in its header, the idempotency key as given", async () => {
    const fetcher = ok();
    expect(await sendMail(mail, { env, fetcher, log: vi.fn() })).toEqual({ sent: true });
    const [url, init] = fetcher.mock.calls[0] as [string, RequestInit];
    expect(url).toBe("https://api.resend.com/emails");
    expect(init.headers).toMatchObject({ Authorization: "Bearer re_test_key", "Idempotency-Key": "member-invite/m1/1" });
    expect(JSON.parse(String(init.body))).toEqual({ from: env.MIZAN_MAIL_FROM, to: mail.to, subject: mail.subject, html: mail.html, text: mail.text });
  });
  it("another address of the API only on this machine: a wrong setting never sends the key or a message elsewhere", async () => {
    const at = async (RESEND_BASE_URL: string) => { const fetcher = ok(); await sendMail(mail, { env: { ...env, RESEND_BASE_URL }, fetcher, log: vi.fn() }); return fetcher.mock.calls[0][0]; };
    expect(await at("http://127.0.0.1:54398")).toBe("http://127.0.0.1:54398/emails");
    for (const other of ["https://evil.example", "http://127.0.0.1.evil.example", "not a url", ""]) expect(await at(other), other).toBe("https://api.resend.com/emails");
  });
  it("never throws, and never logs the key, the recipient, the subject or the link", async () => {
    const log = vi.fn();
    const refused = vi.fn().mockResolvedValue(new Response("{}", { status: 422 }));
    expect(await sendMail(mail, { env, fetcher: refused, log })).toEqual({ sent: false, reason: "http_422" });
    expect(await sendMail(mail, { env, fetcher: vi.fn().mockRejectedValue(new Error("offline secret-link")), log })).toEqual({ sent: false, reason: "network" });
    const none = ok();
    expect(await sendMail(mail, { env: {}, fetcher: none, log })).toEqual({ sent: false, reason: "not_configured" });
    expect(none).not.toHaveBeenCalled();
    expect(log).toHaveBeenCalledTimes(3);
    expect(JSON.stringify(log.mock.calls)).not.toMatch(/re_test_key|sara@|دعوة|secret-link/);
  });
});
