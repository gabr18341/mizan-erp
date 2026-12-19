// The seller's identity on the public share page (Mizan missing fields M3), pure: what public_document_view's `company` carries (migration
// 20270121000003: {name, legal_name, name_en, tax_number, commercial_registration, address, city, country, phone, email}; an older server
// sends {name} only) as the lines the page shows. Every absent or blank field is left out, so a company without them shows exactly its name,
// as before.
import type { SharedCompany } from "@/types/share";

export type SharedCompanyLines = {
  /** the name at the top, on every language: the registered legal name when set, else the company name (as the A4 print) */
  title: string;
  /** the English name under it, on every language, when set and different from the title (as the A4 print) */
  nameEn: string | null;
  taxNumber: string | null;
  commercialRegistration: string | null;
  /** the company's address (with its city and country), phone and email on one line; null when none is set */
  contact: string | null;
};

const text = (v: unknown): string | null => (typeof v === "string" && v.trim() !== "" ? v.trim() : null);

export function sharedCompanyLines(company: SharedCompany, opts: { en: boolean; both: boolean }): SharedCompanyLines {
  // the legal name is what a tax invoice must name, so it is the title on an English page too; the English name is an extra line under it
  const title = text(company.legal_name) ?? company.name;
  const nameEn = text(company.name_en);
  const place = [text(company.address), text(company.city), text(company.country)].filter((x): x is string => x !== null);
  const contact = [place.length > 0 ? place.join(opts.en && !opts.both ? ", " : "، ") : null, text(company.phone), text(company.email)]
    .filter((x): x is string => x !== null);
  return {
    title,
    nameEn: nameEn && nameEn !== title ? nameEn : null,
    taxNumber: text(company.tax_number),
    commercialRegistration: text(company.commercial_registration),
    contact: contact.length > 0 ? contact.join(" · ") : null,
  };
}

/** true when the page shows anything under the name (the identity block is rendered only then). */
export function hasIdentityLines(l: SharedCompanyLines): boolean {
  return !!(l.nameEn || l.taxNumber || l.commercialRegistration || l.contact);
}
