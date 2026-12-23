// The party of a document as the document shows it (Mizan missing fields M7, migration 20270121000007): the customer or supplier as he was
// when the document was issued (its party_snapshot), else - a draft, a document of before M7 that has none, a voucher of an employee - as he
// is now (the live row). Pure: the readers (sales / purchases repositories, the POS print) call it; nothing here reads a database.
//
// The snapshot's shape (v1, written only by the database: private.customer_party_snapshot / private.supplier_party_snapshot):
//   customer {v:1, kind:'customer', code, name, customer_type, tax_number, commercial_registration, contact_name, phone, email, address, is_cash_customer}
//   supplier {v:1, kind:'supplier', code, name, tax_number, commercial_registration, contact_name, phone, email, address}
// Never a national ID or bank data (a database check refuses those keys). A document prints the name, the tax number and the commercial
// registration; this module reads nothing else, so a key it does not know (or a future one) never reaches a page.

/** What a document shows of its party: the name, and the tax number and commercial registration when set (null = not set). */
export type PartyIdentity = { name: string; taxNumber: string | null; commercialRegistration: string | null; /** T009: a customer's English name, when he has one */ nameEn?: string };

/** T009: a category of customers or suppliers, as a form and a filter offer it. */
export type PartyCategoryKind = "customer" | "supplier";
export type PartyCategory = { id: string; kind: PartyCategoryKind; nameAr: string; nameEn: string | null; isActive: boolean };

/** The party's name on a paper: Arabic alone; on an English paper his English name when he has one; on one in both languages the two. */
export function paperName(name: string, nameEn: string | null | undefined, paper: { en: boolean; both?: boolean }): string {
  if (!nameEn || nameEn === name) return name;
  return paper.both ? `${name} / ${nameEn}` : paper.en ? nameEn : name;
}

/** The party shown, and where it came from: the document's snapshot (as issued) or the party's live row. */
export type PartyShown = PartyIdentity & { fromSnapshot: boolean };

/** The party's live row as a reader has it (the columns of customers / suppliers); null / undefined = not readable. */
export type LiveParty = { name?: string | null; name_en?: string | null; tax_number?: string | null; commercial_registration?: string | null } | null | undefined;

// the longest value the database keeps (customers / suppliers checks: name 1..200, tax_number 1..40, commercial_registration 1..60)
const MAX = { name: 200, tax_number: 40, commercial_registration: 60 } as const;

/**
 * One value as plain one-line text: bidi overrides / isolates dropped, control characters and line breaks made a space, runs of spaces
 * folded (the database refuses all of them; a value read back is still not trusted), trimmed, capped; null when empty or not a string.
 */
function oneLine(v: unknown, max: number): string | null {
  if (typeof v !== "string") return null;
  const text = Array.from(v.replace(/[\u202A-\u202E\u2066-\u2069]/g, "").replace(/[\u0000-\u001F\u007F-\u009F\u2028\u2029]/g, " ").replace(/\s+/g, " ").trim())
    .slice(0, max).join("").trim();
  return text === "" ? null : text;
}

const english = (v: unknown): { nameEn?: string } => { const nameEn = oneLine(v, MAX.name); return nameEn === null ? {} : { nameEn }; };

/**
 * The identity a document's party_snapshot holds, or null when there is none or it is not a usable snapshot (not an object, no name):
 * the caller then shows the live row. Never throws.
 */
export function partySnapshot(v: unknown): PartyIdentity | null {
  if (!v || typeof v !== "object" || Array.isArray(v)) return null;
  const o = v as Record<string, unknown>;
  const name = oneLine(o.name, MAX.name);
  if (name === null) return null;
  return { name, taxNumber: oneLine(o.tax_number, MAX.tax_number), commercialRegistration: oneLine(o.commercial_registration, MAX.commercial_registration), ...english(o.name_en) };
}

/** The party a document shows: its snapshot first, else the live row (name "" when neither is readable). */
export function partyShown(snapshot: unknown, live: LiveParty): PartyShown {
  const snap = partySnapshot(snapshot);
  if (snap) return { ...snap, fromSnapshot: true };
  return {
    name: oneLine(live?.name, MAX.name) ?? "",
    taxNumber: oneLine(live?.tax_number, MAX.tax_number),
    commercialRegistration: oneLine(live?.commercial_registration, MAX.commercial_registration),
    ...english(live?.name_en),
    fromSnapshot: false,
  };
}

/** Whether a document has anything to show of its party besides the name (a tax number or a commercial registration). */
export function hasPartyIdentity(p: { taxNumber?: string | null; commercialRegistration?: string | null } | null | undefined): boolean {
  return !!p && ((typeof p.taxNumber === "string" && p.taxNumber.trim() !== "") || (typeof p.commercialRegistration === "string" && p.commercialRegistration.trim() !== ""));
}
