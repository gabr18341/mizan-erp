// The e-mail to the platform team when a company submits a subscription request (owner decision 6b). Pure: built and tested without
// any network; src/features/billing/mailer.ts sends it.

export type RequestEmailInput = {
  requestId: string;
  number: string;
  companyName: string;
  referenceCode: string;
  planName: string;
  period: "month" | "year";
  extraBranches: number;
  extraUsers: number;
  total: number;
  amountPaid: number;
  currency: string;
  /** null when nothing is due (no transfer; T005 Task 10c) */
  methodName: string | null;
  transactionNo: string | null;
  transferDate: string | null;
  adminUrl: string;
  /** T005 Task 10c: renewal or change inside the paid period, and the credit used / earned of the submit quote */
  mode?: "renew" | "change";
  creditUsed?: number;
  creditEarned?: number;
};

/** The app's production host (docs/ops/auth-email.md: Site URL https://app.mizan-erp-sd.com). */
export const APP_HOST = "app.mizan-erp-sd.com";
const ALLOWED_HOSTS: readonly string[] = [APP_HOST];

/**
 * fix round 1 (m1): the /admin link of the e-mail. The request's Origin is only a hint: an allowed host keeps it, anything else (a preview,
 * localhost, a forged header) gets the canonical host; always https.
 */
export function adminRequestsUrl(origin: string | null | undefined): string {
  let host = APP_HOST;
  try {
    const h = origin ? new URL(origin).hostname : "";
    if (ALLOWED_HOSTS.includes(h)) host = h;
  } catch {
    // not a URL: the canonical host
  }
  return `https://${host}/admin#requests`;
}

const esc = (s: string) => s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
const money = (n: number, currency: string) => `${n.toFixed(2)} ${currency}`;

/** MIZAN_ADMIN_EMAILS: addresses separated by commas, semicolons or spaces; anything that is not an address is dropped. */
export function parseAdminEmails(raw: string | undefined): string[] {
  return (raw ?? "").split(/[,;\s]+/).map((s) => s.trim()).filter((s) => /^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(s));
}

export function buildRequestEmail(i: RequestEmailInput): { subject: string; text: string; html: string } {
  // «كتبه المالك»: what the company owner typed (name, transaction number, date, amount) is unchecked until the transfer is verified
  const owner = " (كتبه المالك)";
  const rows: [string, string][] = [
    ["رقم الطلب", i.number],
    ["الشركة" + owner, i.companyName],
    ["الرمز المرجعي", i.referenceCode],
    ["الباقة", i.planName],
    ["المدة", i.period === "year" ? "سنة" : "شهر"],
    ["فروع إضافية", String(i.extraBranches)],
    ["مستخدمون إضافيون", String(i.extraUsers)],
    ["نوع الطلب", i.mode === "change" ? "تغيير داخل الفترة المدفوعة (بالتناسب)" : "فترة جديدة"],
    ["المبلغ المستحق", money(i.total, i.currency)],
    ...(i.creditUsed ? [["رصيد مستخدم", money(i.creditUsed, i.currency)] as [string, string]] : []),
    ...(i.creditEarned ? [["رصيد يُضاف للشركة", money(i.creditEarned, i.currency)] as [string, string]] : []),
    ...(i.methodName === null ? [["التحويل", "لا تحويل — لا مبلغ مستحق"] as [string, string]] : [
      ["المبلغ المحوّل" + owner, money(i.amountPaid, i.currency)],
      ["طريقة الدفع", i.methodName],
      ["رقم العملية" + owner, i.transactionNo ?? "—"],
      ["تاريخ التحويل" + owner, i.transferDate ?? "—"],
    ] as [string, string][]),
  ];
  const subject = `طلب اشتراك ${i.number} — ${i.companyName}`;
  const text = [`طلب اشتراك جديد في ميزان ينتظر المراجعة. ما كتبه المالك لا يُعتمد قبل التحقق من التحويل.`, "", ...rows.map(([k, v]) => `${k}: ${v}`), "", `راجعه واعتمده: ${i.adminUrl}`].join("\n");
  const html = `<!doctype html><html lang="ar" dir="rtl"><body style="font-family:Tahoma,Arial,sans-serif;color:#111">
<p>طلب اشتراك جديد في ميزان ينتظر المراجعة. ما كتبه المالك لا يُعتمد قبل التحقق من التحويل.</p>
<table cellpadding="6" style="border-collapse:collapse">${rows
    .map(([k, v]) => `<tr><th align="right" style="border-bottom:1px solid #ddd">${esc(k)}</th><td style="border-bottom:1px solid #ddd">${esc(v)}</td></tr>`)
    .join("")}</table>
<p><a href="${esc(i.adminUrl)}">افتح طلبات الاشتراك في لوحة المنصة</a></p>
</body></html>`;
  return { subject, text, html };
}
