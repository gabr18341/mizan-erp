/**
 * The course sign-up form's answers and their rules, shared by the form (to help the visitor) and by the API (which trusts nothing the form says).
 * The codes are the ones the database accepts (supabase/migrations/20270201000001_marketing_course.sql); the words shown are in i18n/course.ts.
 */
export const choices = {
  status: ["student", "graduate", "working", "other"],
  major: ["accounting", "business", "economics", "mis", "other"],
  software: ["none", "excel", "daftra", "odoo", "quickbooks", "other"],
  level: ["1", "2", "3", "4", "5"],
  topics: ["journal", "sales", "stock", "reports", "currency", "pos", "closing"],
  certificate: ["yes", "no", "undecided"],
  source: ["facebook", "instagram", "linkedin", "whatsapp", "friend", "university", "other"],
} as const;

export type Answers = {
  full_name: string; whatsapp: string; email: string; city: string;
  status: string; status_other: string; university: string; study_year: string; major: string; major_other: string;
  software: string[]; software_other: string; level: string;
  topics: string[]; certificate: string; source: string; source_other: string; notes: string; consent: boolean;
};
export type Field = keyof Answers;
export type Problem = "required" | "short" | "phone" | "phone_code" | "email" | "choose" | "consent";

export const empty: Answers = {
  full_name: "", whatsapp: "", email: "", city: "",
  status: "", status_other: "", university: "", study_year: "", major: "", major_other: "",
  software: [], software_other: "", level: "",
  topics: [], certificate: "", source: "", source_other: "", notes: "", consent: false,
};

/** Longest text of each written field; the same numbers as the database's checks. */
export const maxLength = {
  full_name: 120, whatsapp: 30, email: 254, city: 80, status_other: 120, university: 160, study_year: 40,
  major_other: 120, software_other: 120, source_other: 120, notes: 1000,
} as const;

/** The form's sections, in order, with the fields a visitor must fill in each. */
export const sections: Field[][] = [["full_name", "whatsapp", "email", "city"], ["status"], ["topics", "certificate", "consent"]];

const latinDigits = (s: string) =>
  s.replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x660)).replace(/[۰-۹]/g, (d) => String(d.charCodeAt(0) - 0x6f0));

/** A phone number in the form wa.me needs (249912345678), or what is wrong with it. A missing country code is asked for, never guessed. */
export function readPhone(input: string): { number: string } | { problem: Problem } {
  let d = latinDigits(input).replace(/[\s\u00a0\u200e\u200f\u061c\u202a-\u202e\u2066-\u2069().\-+]/g, "");
  if (!d) return { problem: "required" };
  if (!/^\d+$/.test(d)) return { problem: "phone" };
  if (d.startsWith("00")) d = d.slice(2);
  else if (d.startsWith("0")) return { problem: "phone_code" };
  if (d.startsWith("2490")) d = `249${d.slice(4)}`; // +249 0912…: the zero is not dialled after the code
  if (d.length < 10) return { problem: "phone_code" };
  if (d.length > 15 || d.startsWith("0") || (d.startsWith("249") && !/^249[19]\d{8}$/.test(d))) return { problem: "phone" };
  return { number: d };
}

/** One line of text: control characters and doubled spaces out, and no leading sign a spreadsheet would run as a formula (the list is exported to CSV). */
const tidy = (v: unknown, max: number, lines = false) => {
  if (typeof v !== "string") return "";
  const s = v.normalize("NFC").replace(lines ? /[\u0000-\u0009\u000b-\u001f\u007f]/g : /[\u0000-\u001f\u007f]/g, " ").replace(/ {2,}/g, " ").trim();
  return s.replace(/^[=+\-@\s]+/, "").slice(0, max).trim();
};
const one = (v: unknown, list: readonly string[]) => (typeof v === "string" && list.includes(v) ? v : "");
const many = (v: unknown, list: readonly string[]) => (Array.isArray(v) ? list.filter((c) => v.includes(c)) : []);

/** Reads anything into clean answers: unknown choices are dropped, and an «other» text stays only beside its own «other». */
export function clean(raw: unknown): Answers {
  const r = (raw && typeof raw === "object" ? raw : {}) as Record<string, unknown>;
  const text = (k: keyof typeof maxLength) => tidy(r[k], maxLength[k]);
  const status = one(r.status, choices.status), major = one(r.major, choices.major), source = one(r.source, choices.source);
  const picked = many(r.software, choices.software);
  const software = picked.includes("none") ? ["none"] : picked;
  const phone = typeof r.whatsapp === "string" ? readPhone(r.whatsapp) : { problem: "required" as const };
  return {
    full_name: text("full_name"), whatsapp: "number" in phone ? phone.number : typeof r.whatsapp === "string" ? r.whatsapp.slice(0, 30) : "",
    email: latinDigits(text("email")).toLowerCase(), city: text("city"),
    status, status_other: status === "other" ? text("status_other") : "",
    university: text("university"), study_year: text("study_year"),
    major, major_other: major === "other" ? text("major_other") : "",
    software, software_other: software.includes("other") ? text("software_other") : "",
    level: one(r.level, choices.level),
    topics: many(r.topics, choices.topics), certificate: one(r.certificate, choices.certificate),
    source, source_other: source === "other" ? text("source_other") : "",
    notes: tidy(r.notes, maxLength.notes, true), consent: r.consent === true,
  };
}

/** What still needs the visitor's attention in answers that went through clean(). */
/** One plain address, as the database checks it: no «name <address>», no lists, no quoted or look-alike letters. */
const EMAIL = /^[a-z0-9_%+-]+(\.[a-z0-9_%+-]+)*@([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z][a-z0-9-]*[a-z0-9]$/;
const letters = (s: string) => [...s].length; // as the database counts: an emoji is one, not two
export function problems(a: Answers): Partial<Record<Field, Problem>> {
  const out: Partial<Record<Field, Problem>> = {};
  if (!a.full_name) out.full_name = "required"; else if (letters(a.full_name) < 3) out.full_name = "short";
  const phone = readPhone(a.whatsapp);
  if ("problem" in phone) out.whatsapp = phone.problem;
  else if (phone.number !== a.whatsapp) out.whatsapp = "phone"; // clean() could not read it and kept it as typed
  if (!a.email) out.email = "required"; else if (!EMAIL.test(a.email) || a.email.length > maxLength.email) out.email = "email";
  if (!a.city) out.city = "required"; else if (letters(a.city) < 2) out.city = "short";
  if (!a.status) out.status = "choose";
  if (!a.topics.length) out.topics = "choose";
  if (!a.certificate) out.certificate = "choose";
  if (!a.consent) out.consent = "consent";
  return out;
}
