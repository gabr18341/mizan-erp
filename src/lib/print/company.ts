// The seller as every printed document shows it (unified printing): one model for the letterhead of an A4 document, a report's print
// header and the public share page. Pure, shared layer: the POS print templates (src/pos/print) and the React print components both read it.
//
// The source is the company's identity as the server sends it (M3, migration 20270121000003): a document's seller_snapshot, the share
// RPC's `company` or the live companies row: {name, legal_name, name_en, tax_number, commercial_registration, address, city, country, phone,
// email}, each absent or null when not set. An older server sends {name} only: the letterhead is then the name alone.

export type CompanyIdentitySource = {
  name: string;
  legal_name?: string | null; name_en?: string | null; tax_number?: string | null; commercial_registration?: string | null;
  address?: string | null; city?: string | null; country?: string | null; phone?: string | null; email?: string | null;
};

/** The branch that issued the document, when it is known (its name in the reader's language, its address with its city, its phone). */
export type BranchSource = { name_ar: string; name_en?: string | null; address?: string | null; /** T009 */ city?: string | null; phone?: string | null } | null | undefined;

export type PrintCompany = {
  /** the name at the top: the registered legal name when set (what a tax invoice must name), else the company name */
  title: string;
  /** the English name under it, on every language, when set and different from the title */
  nameEn: string | null;
  taxNumber: string | null;
  commercialRegistration: string | null;
  /** the company's address (with its city and country), phone and email: the parts of one line, spaced apart by the paper, never joined by a sign
   *  that would hang at the end of a line that wraps; empty when none is set */
  contact: string[];
  /** the issuing branch, its address and phone, the same way; empty when the document names no branch */
  branch: string[];
};

/** «+249 91 234 5678» inside an Arabic line keeps its order (the groups of a number with spaces would turn round) and stays on one line. */
const phoneText = (v: unknown): string | null => { const p = text(v); return p === null ? null : `\u2066${p.replace(/ /g, "\u00a0")}\u2069`; };

const text = (v: unknown): string | null => (typeof v === "string" && v.trim() !== "" ? v.trim() : null);

/** The letterhead of a document from the company's identity (and the branch that issued it, when known). */
export function printCompany(company: CompanyIdentitySource, opts: { en: boolean; both?: boolean; branch?: BranchSource }): PrintCompany {
  const title = text(company.legal_name) ?? company.name;
  const nameEn = text(company.name_en);
  const arabicList = !opts.en || opts.both;
  const place = [text(company.address), text(company.city), text(company.country)].filter((x): x is string => x !== null);
  const contact = [place.length > 0 ? place.join(arabicList ? "، " : ", ") : null, phoneText(company.phone), text(company.email)]
    .filter((x): x is string => x !== null);
  const b = opts.branch;
  const branchName = b ? (opts.en && text(b.name_en) ? text(b.name_en) : text(b.name_ar)) : null;
  const branchPlace = b ? [text(b.address), text(b.city)].filter((x) => x !== null) : [];
  const branch = b ? [branchName, branchPlace.length > 0 ? branchPlace.join(arabicList ? "، " : ", ") : null, phoneText(b.phone)].filter((x): x is string => x !== null) : [];
  return {
    title,
    nameEn: nameEn && nameEn !== title ? nameEn : null,
    taxNumber: text(company.tax_number),
    commercialRegistration: text(company.commercial_registration),
    contact,
    branch,
  };
}

/** The seller a document keeps (seller_snapshot), or null when it has none or it is not one: the company as it is now is printed then. */
export function sellerSnapshot(v: unknown): CompanyIdentitySource | null {
  if (!v || typeof v !== "object" || Array.isArray(v)) return null;
  return text((v as Record<string, unknown>).name) === null ? null : (v as CompanyIdentitySource);
}
