// The company settings page (nav round N4 item 5), pure: the WhatsApp texts, the scale-label format and the receipt, as the page edits them and
// as company_update_settings takes them (migration 20270113000004). The server validates; these rules let the page say what is wrong first.
import { parseScaleBarcode, scaleConfigFromSettings } from "@/lib/pos/scale-barcode";
import type { ScaleBarcode } from "@/lib/pos/scale-barcode";

export const TEMPLATE_KINDS = ["invoice", "sales_return", "customer_receipt", "statement", "reminder"] as const;
export type TemplateKind = (typeof TEMPLATE_KINDS)[number];

/** The placeholders each kind may use (anything else in braces is refused: whatsapp_template.<kind>/placeholder). */
export const PLACEHOLDERS: Record<TemplateKind, readonly string[]> = {
  invoice: ["customer_name", "number", "total", "link"],
  sales_return: ["customer_name", "number", "total", "link"],
  customer_receipt: ["customer_name", "number", "total", "link"],
  reminder: ["customer_name", "number", "total", "link"],
  statement: ["customer_name", "total", "date"],
};

// control characters but tab / LF / CR, and bidi overrides and isolates (U+202A-202E, U+2066-2069): refused by the server (review m-5)
const FORBIDDEN = /[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F‪-‮⁦-⁩]/;

export type TextProblem = { code: "tooLong" | "control" | "placeholder" | "noLink" | "noTotal"; bad?: string };

/**
 * The kinds whose message carries a document's link (nav N4a review I1): their text must contain {link}, or the customer would get a
 * sentence and no document. The statement has no public page (the server refuses {link} there); the sends add the link anyway.
 */
export const LINK_KINDS: ReadonlySet<TemplateKind> = new Set(["invoice", "sales_return", "customer_receipt", "reminder"]);

/** What is wrong with one text before it is sent; null = fine (an empty text means «use the app's text»). */
export function templateProblem(text: string, kind: TemplateKind): TextProblem | null {
  const v = text.trim();
  if (v === "") return null;
  if ([...v].length > 1000) return { code: "tooLong" };
  if (FORBIDDEN.test(v)) return { code: "control" };
  const bad = [...v.matchAll(/\{([^{}]*)\}/g)].map((m) => m[1]).find((p) => !PLACEHOLDERS[kind].includes(p));
  if (bad !== undefined) return { code: "placeholder", bad: `{${bad}}` };
  if (LINK_KINDS.has(kind) && !v.includes("{link}")) return { code: "noLink" };
  // the statement's whole content is its balance (nav N4a re-review N3): a text without {total} would send a greeting and no balance
  return kind === "statement" && !v.includes("{total}") ? { code: "noTotal" } : null;
}

/** The whatsapp_template value: the texts the owner wrote (trimmed); null when none (every kind back to the app's text). */
export function templatePayload(values: Partial<Record<TemplateKind, string>>): Partial<Record<TemplateKind, string>> | null {
  const out: Partial<Record<TemplateKind, string>> = {};
  for (const k of TEMPLATE_KINDS) if ((values[k] ?? "").trim() !== "") out[k] = (values[k] as string).trim();
  return Object.keys(out).length > 0 ? out : null;
}

/** The text with sample values, as the customer would read it. */
export function templatePreview(text: string, sample: Record<string, string>): string {
  return text.replace(/\{(customer_name|number|total|link|date)\}/g, (_, k: string) => sample[k] ?? "");
}

/** The stored texts as the form keeps them. */
export function storedTemplates(raw: unknown): Partial<Record<TemplateKind, string>> {
  const o = raw && typeof raw === "object" && !Array.isArray(raw) ? (raw as Record<string, unknown>) : {};
  return Object.fromEntries(TEMPLATE_KINDS.filter((k) => typeof o[k] === "string").map((k) => [k, o[k] as string]));
}

// ------------------------------------------------------------------ the scale-label format

export type ScaleForm = { prefixes: string; itemCodeLength: string; valueKind: "weight" | "price"; decimals: string };

/** The stored scale_barcode as the form shows it (the readers' defaults where a key is absent; decimals blank = the default). */
export function storedScale(raw: unknown): ScaleForm {
  const o = raw && typeof raw === "object" && !Array.isArray(raw) ? (raw as Record<string, unknown>) : {};
  return {
    prefixes: Array.isArray(o.prefixes) ? o.prefixes.filter((p) => typeof p === "string").join(" ") : "20 21 22 23 24 25 26 27 28 29",
    itemCodeLength: typeof o.item_code_length === "number" ? String(o.item_code_length) : "5",
    valueKind: o.value_kind === "price" ? "price" : "weight",
    decimals: typeof o.decimals === "number" ? String(o.decimals) : "",
  };
}

export type ScalePayload = { prefixes: string[]; item_code_length: number; value_kind: "weight" | "price"; decimals?: number };

/**
 * The scale_barcode value of the form, or the first field that is wrong: 1..10 distinct two-digit prefixes (spaces or commas between), an item code of
 * 1..9 digits, and decimals (blank = 3 for weight, 2 for price) that fit in the 10 - item code digits left for the value.
 */
export function scalePayload(f: ScaleForm): { ok: true; value: ScalePayload } | { ok: false; field: "prefixes" | "itemCodeLength" | "decimals" } {
  const latin = (s: string) => s.replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x660));
  const prefixes = latin(f.prefixes).split(/[\s,،]+/).filter(Boolean);
  if (prefixes.length < 1 || prefixes.length > 10 || !prefixes.every((p) => /^[0-9]{2}$/.test(p)) || new Set(prefixes).size !== prefixes.length) {
    return { ok: false, field: "prefixes" };
  }
  const n = Number(latin(f.itemCodeLength));
  if (!/^[0-9]$/.test(latin(f.itemCodeLength).trim()) || n < 1 || n > 9) return { ok: false, field: "itemCodeLength" };
  const decText = latin(f.decimals).trim();
  if (decText !== "" && !/^[0-9]{1,2}$/.test(decText)) return { ok: false, field: "decimals" };
  const dec = decText === "" ? (f.valueKind === "weight" ? 3 : 2) : Number(decText);
  if (dec > 10 - n) return { ok: false, field: decText === "" ? "itemCodeLength" : "decimals" };
  return { ok: true, value: { prefixes, item_code_length: n, value_kind: f.valueKind, ...(decText === "" ? {} : { decimals: dec }) } };
}

/** «جرّب ملصقاً»: a pasted barcode read with the very reader the till and the server use, under the format being edited. */
export function testLabel(code: string, f: ScaleForm): ScaleBarcode | "format" | "notScale" {
  const p = scalePayload(f);
  if (!p.ok) return "format";
  const cfg = scaleConfigFromSettings(p.value);
  if (!cfg) return "format";
  return parseScaleBarcode(code.trim().replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x660)), cfg) ?? "notScale";
}

// ------------------------------------------------------------------ what invoices and quotes print under their lines (T009)

export type BankAccountForm = { bank: string; holder: string; number: string; iban: string };
export type PrintForm = { footer: string; accounts: BankAccountForm[] };
export const PRINT_FOOTER_MAX = 1000;
export const PRINT_ACCOUNTS_MAX = 2;
export const NO_ACCOUNT: BankAccountForm = { bank: "", holder: "", number: "", iban: "" };

export function storedPrint(footer: unknown, accounts: unknown): PrintForm {
  const text = (v: unknown) => (typeof v === "string" ? v : "");
  const list = Array.isArray(accounts) ? (accounts as (Record<string, unknown> | null)[]).filter((a) => a && typeof a === "object") : [];
  return { footer: text(footer), accounts: list.slice(0, PRINT_ACCOUNTS_MAX).map((a) => ({ bank: text(a!.bank_name), holder: text(a!.account_name), number: text(a!.account_no), iban: text(a!.iban) })) };
}

/** The footer as sent (null = none), or what is wrong with it. */
export function footerPayload(footer: string): { ok: true; value: string | null } | { ok: false; code: "tooLong" | "control" } {
  const v = footer.trim();
  if ([...v].length > PRINT_FOOTER_MAX) return { ok: false, code: "tooLong" };
  return FORBIDDEN.test(v) ? { ok: false, code: "control" } : { ok: true, value: v || null };
}

/** The accounts as sent: one left wholly blank is no account; null = none. */
export function accountsPayload(accounts: BankAccountForm[]): { bank_name: string; account_name: string; account_no: string; iban?: string }[] | null {
  const kept = accounts.map((a) => ({ bank: a.bank.trim(), holder: a.holder.trim(), number: a.number.trim(), iban: a.iban.trim() })).filter((a) => a.bank || a.holder || a.number || a.iban);
  return kept.length === 0 ? null : kept.map((a) => ({ bank_name: a.bank, account_name: a.holder, account_no: a.number, ...(a.iban ? { iban: a.iban } : {}) }));
}

// ------------------------------------------------------------------ the receipt

export type ReceiptForm = { width: "58" | "80"; footer: string };

export function storedReceipt(raw: unknown): ReceiptForm {
  const o = raw && typeof raw === "object" && !Array.isArray(raw) ? (raw as Record<string, unknown>) : {};
  return { width: o.width === 58 ? "58" : "80", footer: typeof o.footer === "string" ? o.footer : "" };
}

/** The receipt value: the width always (so it is never empty), the footer when written (1..300 characters, no control or bidi character). */
export function receiptPayload(f: ReceiptForm): { ok: true; value: { width: 58 | 80; footer?: string } } | { ok: false; code: "tooLong" | "control" } {
  const footer = f.footer.trim();
  if ([...footer].length > 300) return { ok: false, code: "tooLong" };
  if (FORBIDDEN.test(footer)) return { ok: false, code: "control" };
  return { ok: true, value: { width: f.width === "58" ? 58 : 80, ...(footer ? { footer } : {}) } };
}
