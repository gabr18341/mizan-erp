import { describe, expect, it, vi } from "vitest";
import { adminRequestsUrl, buildRequestEmail, parseAdminEmails } from "../email-payload";
import type { RequestEmailInput } from "../email-payload";
import { sendRequestEmail } from "../mailer";

const input: RequestEmailInput = {
  requestId: "0b7e4c1e-1111-4222-8333-444455556666",
  number: "SR-000042",
  companyName: "بقالة <الأمل> & أولاده",
  referenceCode: "MZ-1A2B3C4D",
  planName: "دكان",
  period: "year",
  extraBranches: 1,
  extraUsers: 2,
  total: 184,
  amountPaid: 184,
  currency: "USD",
  methodName: "بنكك",
  transactionNo: "TX-778899",
  transferDate: "2027-01-19",
  adminUrl: "https://app.mizan-erp-sd.com/admin#requests",
};

describe("buildRequestEmail (owner decision 6b: the request details and a link to /admin)", () => {
  const mail = buildRequestEmail(input);
  it("names the request in the subject", () => {
    expect(mail.subject).toContain("SR-000042");
    expect(mail.subject).toContain("بقالة");
  });
  it("carries company, plan, period, add-ons, amount, method, transaction no. and the admin link (text)", () => {
    for (const s of ["MZ-1A2B3C4D", "دكان", "سنة", "1", "2", "184.00 USD", "بنكك", "TX-778899", "2027-01-19", input.adminUrl]) {
      expect(mail.text).toContain(s);
    }
  });
  it("a change with nothing to pay (T005 Task 10c): no transfer rows, the credit earned is named", () => {
    const m = buildRequestEmail({ ...input, total: 0, amountPaid: 0, methodName: null, transactionNo: null, transferDate: null, mode: "change", creditEarned: 3.5 });
    expect(m.text).toContain("لا تحويل");
    expect(m.text).toContain("3.50 USD");
    expect(m.text).toContain("تغيير داخل الفترة");
    expect(m.text).not.toContain("رقم العملية");
  });
  it("escapes the company's own text in the HTML (no markup injection)", () => {
    expect(mail.html).toContain("بقالة &lt;الأمل&gt; &amp; أولاده");
    expect(mail.html).not.toContain("<الأمل>");
    expect(mail.html).toContain(`href="${input.adminUrl}"`);
    expect(mail.html).toContain('dir="rtl"');
  });
});

describe("adminRequestsUrl (fix round 1 m1: never a link to a host the request named)", () => {
  it("keeps the production host and forces https", () => {
    expect(adminRequestsUrl("http://app.mizan-erp-sd.com")).toBe("https://app.mizan-erp-sd.com/admin#requests");
  });
  it("any other host, a bad value or none gives the canonical host", () => {
    for (const o of ["https://evil.example", "https://app.mizan-erp-sd.com.evil.example", "http://localhost:3000", "not a url", null, undefined]) {
      expect(adminRequestsUrl(o)).toBe("https://app.mizan-erp-sd.com/admin#requests");
    }
  });
  it("the admin link is the only link of the HTML; the owner's fields are labelled", () => {
    const mail = buildRequestEmail(input);
    expect(mail.html.match(/<a /g)).toHaveLength(1);
    expect(mail.text).toContain("رقم العملية (كتبه المالك): TX-778899");
  });
});

describe("parseAdminEmails (MIZAN_ADMIN_EMAILS)", () => {
  it("splits on commas, semicolons and spaces and keeps only addresses", () => {
    expect(parseAdminEmails(" a@example.com; b@example.com ,not-an-email  c@example.com ")).toEqual(["a@example.com", "b@example.com", "c@example.com"]);
    expect(parseAdminEmails(undefined)).toEqual([]);
  });
});

describe("sendRequestEmail: never blocks or fails the request", () => {
  const env = { RESEND_API_KEY: "re_test_key", MIZAN_ADMIN_EMAILS: "owner@mizan.test", MIZAN_MAIL_FROM: "Mizan <noreply@mizan.test>" };
  it("skips (no network) when the settings are missing", async () => {
    const fetcher = vi.fn();
    const log = vi.fn();
    expect(await sendRequestEmail(input, { env: {}, fetcher, log })).toEqual({ sent: false, reason: "not_configured" });
    expect(fetcher).not.toHaveBeenCalled();
  });
  it("posts once to the Resend API with an idempotency key and the key only in the header", async () => {
    const fetcher = vi.fn().mockResolvedValue(new Response(JSON.stringify({ id: "em_1" }), { status: 200 }));
    const res = await sendRequestEmail(input, { env, fetcher, log: vi.fn() });
    expect(res).toEqual({ sent: true });
    const [url, init] = fetcher.mock.calls[0] as [string, RequestInit];
    expect(url).toBe("https://api.resend.com/emails");
    const headers = init.headers as Record<string, string>;
    expect(headers.Authorization).toBe("Bearer re_test_key");
    expect(headers["Idempotency-Key"]).toBe(`subscription-request/${input.requestId}`);
    const body = JSON.parse(String(init.body));
    expect(body).toMatchObject({ from: env.MIZAN_MAIL_FROM, to: ["owner@mizan.test"] });
    expect(String(init.body)).not.toContain("re_test_key");
  });
  it("a refused or failed send is logged without the key and resolves", async () => {
    const log = vi.fn();
    const refused = vi.fn().mockResolvedValue(new Response("{}", { status: 403 }));
    expect(await sendRequestEmail(input, { env, fetcher: refused, log })).toEqual({ sent: false, reason: "http_403" });
    const thrown = vi.fn().mockRejectedValue(new Error("offline"));
    expect(await sendRequestEmail(input, { env, fetcher: thrown, log })).toEqual({ sent: false, reason: "network" });
    expect(JSON.stringify(log.mock.calls)).not.toContain("re_test_key");
  });
});
