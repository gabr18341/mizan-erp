// The seller's identity on the public share page (Mizan missing fields M3), pure: what public_document_view's `company` carries (migration
// 20270121000003: {name, legal_name, name_en, tax_number, commercial_registration, address, city, country, phone, email}; an older server
// sends {name} only) as the lines the page shows. Every absent or blank field is left out, so a company without them shows exactly its name,
// as before.
import { hasIdentityLines as hasLines, printCompany } from "@/lib/print/company";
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

/** The seller's lines on the public share page: the unified letterhead model (src/lib/print/company.ts) without the branch. */
export function sharedCompanyLines(company: SharedCompany, opts: { en: boolean; both: boolean }): SharedCompanyLines {
  const { title, nameEn, taxNumber, commercialRegistration, contact } = printCompany(company, opts);
  return { title, nameEn, taxNumber, commercialRegistration, contact };
}

/** true when the page shows anything under the name (the identity block is rendered only then). */
export function hasIdentityLines(l: SharedCompanyLines): boolean {
  return hasLines(l);
}
