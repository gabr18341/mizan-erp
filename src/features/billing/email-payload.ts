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
  methodName: string;
  transactionNo: string;
  transferDate: string;
  adminUrl: string;
};

const esc = (s: string) => s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
const money = (n: number, currency: string) => `${n.toFixed(2)} ${currency}`;

/** MIZAN_ADMIN_EMAILS: addresses separated by commas, semicolons or spaces; anything that is not an address is dropped. */
export function parseAdminEmails(raw: string | undefined): string[] {
  return (raw ?? "").split(/[,;\s]+/).map((s) => s.trim()).filter((s) => /^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(s));
}

export function buildRequestEmail(i: RequestEmailInput): { subject: string; text: string; html: string } {
  const rows: [string, string][] = [
    ["رقم الطلب", i.number],
    ["الشركة", i.companyName],
    ["الرمز المرجعي", i.referenceCode],
    ["الباقة", i.planName],
    ["المدة", i.period === "year" ? "سنة" : "شهر"],
    ["فروع إضافية", String(i.extraBranches)],
    ["مستخدمون إضافيون", String(i.extraUsers)],
    ["المبلغ المحسوب", money(i.total, i.currency)],
    ["المبلغ المحوّل", money(i.amountPaid, i.currency)],
    ["طريقة الدفع", i.methodName],
    ["رقم العملية", i.transactionNo],
    ["تاريخ التحويل", i.transferDate],
  ];
  const subject = `طلب اشتراك ${i.number} — ${i.companyName}`;
  const text = [`طلب اشتراك جديد في ميزان ينتظر المراجعة.`, "", ...rows.map(([k, v]) => `${k}: ${v}`), "", `راجعه واعتمده: ${i.adminUrl}`].join("\n");
  const html = `<!doctype html><html lang="ar" dir="rtl"><body style="font-family:Tahoma,Arial,sans-serif;color:#111">
<p>طلب اشتراك جديد في ميزان ينتظر المراجعة.</p>
<table cellpadding="6" style="border-collapse:collapse">${rows
    .map(([k, v]) => `<tr><th align="right" style="border-bottom:1px solid #ddd">${esc(k)}</th><td style="border-bottom:1px solid #ddd">${esc(v)}</td></tr>`)
    .join("")}</table>
<p><a href="${esc(i.adminUrl)}">افتح طلبات الاشتراك في لوحة المنصة</a></p>
</body></html>`;
  return { subject, text, html };
}
