// The printed receipt (PRD 04 §5.4): branch, number, date and time, cashier, lines, discount, tax, total, payments, change,
// and a QR code of the public link. Built as a standalone HTML document (printed by print-frame.ts in a shadow root of its own), so the
// printout never depends on the screen's styles and works offline. Every text is escaped; labels come from i18n.
import { renderSVG } from "uqr";
import type { PaymentMethod, PosInvoice } from "../types";

export type ReceiptLabels = {
  invoice: string;
  date: string;
  cashier: string;
  customer: string;
  qty: string;
  price: string;
  total: string;
  subtotal: string;
  discount: string;
  tax: string;
  change: string;
  methods: Record<PaymentMethod, string>;
  scan: string;
  thanks: string;
  currency: string;
  /** M3: the labels of the company's tax number and commercial registration (absent: the value prints without a label) */
  taxNumber?: string;
  commercialRegistration?: string;
  /**
   * T7-A4: the labels of the BUYER's tax number and commercial registration («الرقم الضريبي للعميل»), so the paper never shows two
   * «الرقم الضريبي» rows for two parties. Absent (an older caller): the company's labels above.
   */
  customerTaxNumber?: string;
  customerCommercialRegistration?: string;
};

/**
 * The company's legal identity (M3, migration 20270121000003: companies.legal_name ... email, carried by pos_bootstrap / pos_delta
 * `company`), as the documents print it: each field cleaned by companyIdentity, null when not set. `address` joins the company's address,
 * city and country.
 */
export type CompanyIdentity = {
  legalName: string | null;
  nameEn: string | null;
  taxNumber: string | null;
  commercialRegistration: string | null;
  address: string | null;
  phone: string | null;
};

export type ReceiptData = {
  invoice: PosInvoice;
  company: string;
  branch: { name: string; address: string | null; phone: string | null };
  cashier: string;
  customer: string | null;
  /** item_unit_id -> the name printed on the line */
  names: Record<string, string>;
  /** the public link of the invoice (the QR code), or null when it cannot be built */
  shareUrl: string | null;
  /** the time printed, already formatted in the company's zone */
  printedAt: string;
  labels: ReceiptLabels;
  lang: "ar" | "en";
  /** the company's receipt footer (settings `receipt.footer`, already cleaned by receiptFooter): printed in place of the default thanks line */
  footer?: string | null;
  /**
   * The company logo as a data URL (logo-cache.ts cachedLogo, kept on the device for offline printing). Printed only when it is a
   * data:image/(png|jpeg|webp) base64 URL (safeLogo): anything else is omitted, never a broken image or a crafted value in the print frame.
   */
  logo?: string | null;
  /**
   * M3: the company's legal identity (companyIdentity of the cached company). The legal name prints in place of `company` when set; the tax
   * number, the commercial registration and the company's address and phone print under it when set. Absent / all null: the header is
   * exactly as before.
   */
  identity?: CompanyIdentity | null;
  /**
   * M7: the buyer's tax number and commercial registration (receiptBuyer: kept on the invoice at the sale, else the cached customer), printed labelled
   * under the customer's name when he is printed (not the cash customer). Absent / null / nothing set: the document is exactly as before.
   * Never a national ID (the server never sends it to a till).
   */
  customerIdentity?: CustomerIdentity | null;
};

/** M7: what a document prints of its customer besides his name. */
export type CustomerIdentity = { taxNumber: string | null; commercialRegistration: string | null };

/** The only logo the print frame shows: a base64 PNG / JPEG / WebP data URL (no SVG, no remote URL, no attribute break-out). */
export const LOGO_DATA_URL = /^data:image\/(png|jpeg|webp);base64,[A-Za-z0-9+/=]+$/;

/** The logo when it is safe to print, else null. */
export function safeLogo(v: unknown): string | null {
  return typeof v === "string" && LOGO_DATA_URL.test(v) ? v : null;
}

/** The <img> of a safe logo, or "" (the class `logo` is styled by each document). */
export function logoImg(v: unknown): string {
  const logo = safeLogo(v);
  return logo ? `<img class="logo" src="${escapeHtml(logo)}" alt="">` : "";
}

/** The longest footer the server keeps (company_update_settings: receipt.footer 1..300 characters). */
export const RECEIPT_FOOTER_MAX = 300;

/**
 * The footer text of the setting `receipt` ({width?, footer?}) as plain text for the print: line breaks kept, control characters and
 * bidi overrides dropped (the server refuses them; a cached value is not trusted), trimmed, capped at the server's 300 characters.
 * null when there is none (the default thanks line prints).
 */
export function receiptFooter(setting: unknown): string | null {
  const raw = setting && typeof setting === "object" ? (setting as { footer?: unknown }).footer : null;
  if (typeof raw !== "string") return null;
  const text = Array.from(raw.replace(/\r\n?/g, "\n").replace(/[\u0000-\u0009\u000B-\u001F\u007F-\u009F\u202A-\u202E\u2066-\u2069]/g, "").trim()).slice(0, RECEIPT_FOOTER_MAX).join("").trim();
  return text === "" ? null : text;
}

// M3: the longest value the server keeps for each identity field (company_profile_update / the companies checks)
const IDENTITY_MAX = { legal_name: 200, name_en: 200, tax_number: 40, commercial_registration: 60, address: 500, city: 100, country: 100, phone: 30 } as const;

/**
 * One identity value as plain one-line text: bidi overrides / isolates dropped, control characters and line breaks made a space, runs of
 * spaces folded (the server refuses all of them; a cached value is not trusted), trimmed, capped at the server's length; null when empty or
 * not a string.
 */
function identityText(v: unknown, max: number): string | null {
  if (typeof v !== "string") return null;
  const text = Array.from(v.replace(/[\u202A-\u202E\u2066-\u2069]/g, "").replace(/[\u0000-\u001F\u007F-\u009F]/g, " ").replace(/\s+/g, " ").trim()).slice(0, max).join("").trim();
  return text === "" ? null : text;
}

/**
 * M3: the identity of a company object as the bootstrap / delta delivered it (or as an older cache kept it: a key it lacks is null, so an
 * older payload prints exactly as before). Never throws on a malformed value.
 */
export function companyIdentity(company: unknown, lang: "ar" | "en" = "ar"): CompanyIdentity {
  const o = company && typeof company === "object" && !Array.isArray(company) ? (company as Record<string, unknown>) : {};
  const t = (k: keyof typeof IDENTITY_MAX) => identityText(o[k], IDENTITY_MAX[k]);
  const place = [t("address"), t("city"), t("country")].filter((x): x is string => x !== null);
  return {
    legalName: t("legal_name"), nameEn: t("name_en"), taxNumber: t("tax_number"), commercialRegistration: t("commercial_registration"),
    address: place.length > 0 ? place.join(lang === "en" ? ", " : "، ") : null, phone: t("phone"),
  };
}

const NAME_MAX = 200;

/**
 * T007 Task 3 (T7-A1): the seller a receipt prints. An invoice that kept its seller at the sale (printedSeller) prints that seller: its
 * name, and its legal identity cleaned as a cached one (companyIdentity: not trusted), whatever the cache holds now. An invoice of an older
 * build (no printedSeller, or a value that is not an object) prints the cached company's NAME only, with no identity lines: the mirror of
 * the server's name-only backfill (an older sale never takes a profile filled after it). A kept seller whose name is not a text prints the
 * cached name with its own (cleaned) identity. Never throws.
 */
export function receiptSeller(
  invoice: Pick<PosInvoice, "printedSeller">,
  cachedCompany: unknown,
  lang: "ar" | "en",
): { company: string; identity: CompanyIdentity | null } {
  const cachedName = cachedCompany && typeof cachedCompany === "object" && typeof (cachedCompany as { name?: unknown }).name === "string"
    ? (cachedCompany as { name: string }).name : "";
  const kept: unknown = (invoice as { printedSeller?: unknown }).printedSeller;
  if (!kept || typeof kept !== "object" || Array.isArray(kept)) return { company: cachedName, identity: null };
  const name = identityText((kept as { name?: unknown }).name, NAME_MAX);
  return { company: name ?? cachedName, identity: companyIdentity(kept, lang) };
}

/** The name a document prints at its top: the legal name when set, else the company name (as before M3). */
export function documentCompanyName(d: Pick<ReceiptData, "company" | "identity">): string {
  return d.identity?.legalName ?? d.company;
}

/**
 * The identity lines under the company name (M3), each a `<p>`: the tax number and the commercial registration (labelled), the company's
 * address and phone. "" when none is set, so a company without them prints exactly as before.
 */
export function identityLines(d: Pick<ReceiptData, "identity" | "labels">): string {
  const id = d.identity;
  if (!id) return "";
  const labelled = (label: string | undefined, v: string | null) =>
    v === null ? "" : `<p>${label ? `${escapeHtml(label)}: ` : ""}<bdi>${escapeHtml(v)}</bdi></p>`;
  return labelled(d.labels.taxNumber, id.taxNumber) + labelled(d.labels.commercialRegistration, id.commercialRegistration)
    + [id.address, id.phone].filter((x): x is string => x !== null).map((x) => `<p><bdi>${escapeHtml(x)}</bdi></p>`).join("");
}

/**
 * M7: the buyer's identity as a receipt prints it, from the cached customer (local-repository customerLegal), each value cleaned as the
 * company's (a cached value is not trusted) and capped at the server's length (tax number 40, registration 60). null when neither is set,
 * or for anything that is not such an object (an older cache prints exactly as before). Never throws.
 */
export function receiptCustomerIdentity(v: { taxNumber?: unknown; commercialRegistration?: unknown } | null | undefined): CustomerIdentity | null {
  if (!v || typeof v !== "object" || Array.isArray(v)) return null;
  const taxNumber = identityText(v.taxNumber, IDENTITY_MAX.tax_number);
  const commercialRegistration = identityText(v.commercialRegistration, IDENTITY_MAX.commercial_registration);
  return taxNumber === null && commercialRegistration === null ? null : { taxNumber, commercialRegistration };
}

/**
 * M7 (fix round 1), T007 Task 3 (T7-A5): the buyer a receipt prints is what the invoice kept at the sale (printedCustomer: his name, tax
 * number and registration then), so a reprint never prints newer data; the NAME always stays:
 * - an invoice of an older build (no printedCustomer): the cached customer's name only, never a tax number or registration (they may have
 *   been added after the sale);
 * - printedCustomer null with a customer_id whose cached customer is not the cash customer (the till did not have him in its cache at the
 *   sale): his name only;
 * - the cash customer, or no customer: nothing.
 * `cached` is the device's customer of the invoice's customer_id (the caller reads it). Every value is cleaned as a cached one (not
 * trusted); a malformed kept buyer prints none. Never throws.
 */
export function receiptBuyer(
  invoice: Pick<PosInvoice, "printedCustomer"> & Partial<Pick<PosInvoice, "customer_id">>,
  cached: { name: string; is_cash_customer: boolean; tax_number?: unknown; commercial_registration?: unknown } | null | undefined,
): { customer: string | null; customerIdentity: CustomerIdentity | null } {
  const none = { customer: null, customerIdentity: null };
  const cachedName = () => {
    const name = cached && !cached.is_cash_customer ? identityText(cached.name, NAME_MAX) : null;
    // fix round 1: the cleaned name is what prints (a cached value is not trusted), as receiptSeller does
    return name === null ? none : { customer: name, customerIdentity: null };
  };
  if (!("printedCustomer" in invoice) || invoice.printedCustomer === undefined) return cachedName();
  if (invoice.printedCustomer === null) return invoice.customer_id ? cachedName() : none;
  const kept: unknown = invoice.printedCustomer;
  if (!kept || typeof kept !== "object" || Array.isArray(kept)) return none;
  const k = kept as { name?: unknown; taxNumber?: unknown; commercialRegistration?: unknown };
  // fix round 1: the kept name prints cleaned too (bidi overrides and control characters dropped, capped)
  const name = identityText(k.name, NAME_MAX);
  if (name === null) return none;
  return { customer: name, customerIdentity: receiptCustomerIdentity({ taxNumber: k.taxNumber, commercialRegistration: k.commercialRegistration }) };
}

/** M7: the customer's identity values to print, labelled: [] when the customer is not printed or nothing is set. */
export function customerIdentityRows(d: Pick<ReceiptData, "customer" | "customerIdentity" | "labels">): { label: string; value: string }[] {
  const id = d.customer ? d.customerIdentity : null;
  if (!id) return [];
  return [
    // T7-A4: the buyer's own labels, else (an older caller) the company's
    { label: d.labels.customerTaxNumber ?? d.labels.taxNumber ?? "", value: id.taxNumber },
    { label: d.labels.customerCommercialRegistration ?? d.labels.commercialRegistration ?? "", value: id.commercialRegistration },
  ].filter((r): r is { label: string; value: string } => typeof r.value === "string" && r.value !== "");
}

export function escapeHtml(s: string): string {
  return s.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]!);
}

/** "12345.5" -> "12,345.50" (Latin digits: a receipt printer's font may lack Arabic-Indic ones). */
export function money(v: string): string {
  const neg = v.startsWith("-");
  const [i, f = ""] = (neg ? v.slice(1) : v).split(".");
  const int = i.replace(/^0+(?=\d)/, "").replace(/\B(?=(\d{3})+(?!\d))/g, ",");
  return `${neg ? "-" : ""}${int}.${(f + "00").slice(0, 2)}`;
}

/** A quantity without trailing zeros: "1.250" -> "1.25", "2.000" -> "2". */
export function qty(v: string): string {
  return v.includes(".") ? v.replace(/0+$/, "").replace(/\.$/, "") : v;
}

const isZero = (v: string) => /^-?0*(\.0*)?$/.test(v);

export function receiptHtml(d: ReceiptData, widthMm: 58 | 80): string {
  const L = d.labels;
  const e = escapeHtml;
  const inv = d.invoice;
  const font = widthMm === 58 ? 10 : 12;
  const row = (a: string, b: string, cls = "") => `<tr${cls ? ` class="${cls}"` : ""}><td>${a}</td><td class="n">${b}</td></tr>`;
  const lines = inv.lines.map((l) => {
    const name = e(d.names[l.item_unit_id] ?? "");
    const detail = `${qty(l.qty)} × ${money(l.unit_price)}${isZero(l.discount) ? "" : ` − ${money(l.discount)}`}`;
    return `<tr class="item"><td colspan="2">${name}</td></tr>${row(`<span class="m">${detail}</span>`, money(l.line_total))}`;
  }).join("");
  const totals = [
    row(e(L.subtotal), money(inv.totals.subtotal)),
    isZero(inv.totals.discount_total) ? "" : row(e(L.discount), `−${money(inv.totals.discount_total)}`),
    isZero(inv.totals.tax_total) ? "" : row(e(L.tax), money(inv.totals.tax_total)),
    row(`${e(L.total)} (${e(L.currency)})`, money(inv.totals.total), "grand"),
  ].join("");
  const pays = inv.payments.map((p) => row(e(L.methods[p.method]), p.currency === "USD" ? `${money(p.amount)} USD` : money(p.amount))).join("")
    + (isZero(inv.change_due) ? "" : row(e(L.change), money(inv.change_due)));
  const qr = d.shareUrl ? `<div class="qr">${renderSVG(d.shareUrl, { border: 1 })}<p>${e(L.scan)}</p></div>` : "";
  const branch = [d.branch.address, d.branch.phone].filter(Boolean).map((x) => `<p>${e(x!)}</p>`).join("");
  return `<!doctype html><html lang="${d.lang}" dir="${d.lang === "ar" ? "rtl" : "ltr"}"><head><meta charset="utf-8"><title>${e(inv.number)}</title><style>
@page { size: ${widthMm}mm 297mm; margin: 0; }
* { box-sizing: border-box; }
body { margin: 0; padding: 3mm; width: ${widthMm}mm; font: ${font}px/1.35 "IBM Plex Sans Arabic", Tahoma, Arial, sans-serif; color: #000; }
h1 { font-size: ${font + 3}px; margin: 0 0 1mm; text-align: center; }
p { margin: 0; text-align: center; }
table { width: 100%; border-collapse: collapse; margin-top: 2mm; }
td { padding: 0.4mm 0; vertical-align: top; }
td.n { text-align: end; white-space: nowrap; font-variant-numeric: tabular-nums; }
tr.item td { padding-top: 1.2mm; font-weight: 600; }
.m { color: #000; }
.meta td { font-size: ${font - 1}px; }
.sep { border-top: 1px dashed #000; margin: 2mm 0 0; }
tr.grand td { font-size: ${font + 3}px; font-weight: 700; padding-top: 1mm; }
.qr { margin: 3mm auto 0; width: ${widthMm === 58 ? 28 : 34}mm; text-align: center; }
.qr svg { width: 100%; height: auto; display: block; }
.end { margin-top: 2mm; white-space: pre-line; }
.logo { display: block; margin: 0 auto 2mm; max-width: ${widthMm === 58 ? 40 : 56}mm; max-height: 20mm; width: auto; height: auto; filter: grayscale(1); }
</style></head><body>
${logoImg(d.logo)}<h1>${e(documentCompanyName(d))}</h1>${identityLines(d)}<p>${e(d.branch.name)}</p>${branch}
<table class="meta">${row(e(L.invoice), e(inv.number))}${row(e(L.date), e(d.printedAt))}${row(e(L.cashier), e(d.cashier))}${d.customer ? row(e(L.customer), e(d.customer)) : ""}${customerIdentityRows(d).map((x) => row(e(x.label), `<bdi>${e(x.value)}</bdi>`)).join("")}</table>
<div class="sep"></div><table>${lines}</table>
<div class="sep"></div><table>${totals}</table>
<div class="sep"></div><table>${pays}</table>
${qr}<p class="end">${e(d.footer?.trim() || L.thanks)}</p>
</body></html>`;
}
