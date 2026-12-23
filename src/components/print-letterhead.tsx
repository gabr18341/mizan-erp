import type { ReactNode } from "react";
import { createTranslator } from "next-intl";
import { getLocale, getTranslations } from "next-intl/server";
import arMessages from "@/i18n/ar.json";
import enMessages from "@/i18n/en.json";
import type { PrintLabels, PrintTerm } from "@/components/ui/PrintDocument";
import { printCompany } from "@/lib/print/company";
import type { BranchSource, CompanyIdentitySource, PrintCompany } from "@/lib/print/company";
import { amountInWords } from "@/lib/print/amount-words";
import type { WordsCurrency } from "@/lib/print/amount-words";

/** What every printed document of a company shares (unified printing): spread into PrintDocument or PrintReportHeader. */
export type Letterhead = { company: PrintCompany; logo: string | null; labels: PrintLabels; footer: string };

/**
 * The letterhead from the company's identity: the live row with its signed logo (an in-app document, through a page's
 * platformService.printLetterhead) or the seller as a shared document was issued (the share page: no logo, public_document_view does not
 * send one). `both` (?lang=both on a share link) labels every line in Arabic and English.
 */
export async function letterheadFrom(source: CompanyIdentitySource, logo: string | null, opts: { branch?: BranchSource; both?: boolean } = {}): Promise<Letterhead> {
  const [t, locale] = await Promise.all([getTranslations("printDoc"), getLocale()]);
  const both = opts.both ?? false;
  const tAr = createTranslator({ locale: "ar", messages: arMessages, namespace: "printDoc" });
  const tEn = createTranslator({ locale: "en", messages: enMessages, namespace: "printDoc" });
  const label = (k: "taxNumber" | "commercialRegistration" | "printedBy" | "number" | "branch" | "statusLabel" | "phone" | "address") => (both ? `${tAr(k)} · ${tEn(k)}` : t(k));
  return {
    company: printCompany(source, { en: locale === "en", both, branch: opts.branch }),
    logo,
    labels: {
      taxNumber: label("taxNumber"), commercialRegistration: label("commercialRegistration"), number: label("number"), branch: label("branch"), status: label("statusLabel"),
      phone: label("phone"), address: label("address"),
    },
    footer: label("printedBy"),
  };
}

/**
 * The rows of a customer's or supplier's box: his name under what he is (`role`), then his code, tax number, commercial registration, phone and
 * address, each only when the page has it (M7: name, tax number and registration are the document's snapshot first, as the repositories'
 * partyShown gives them). A value that is not set has no row.
 */
export function partyRows(role: ReactNode, party: {
  name: string; code?: string | null; taxNumber?: string | null; commercialRegistration?: string | null; phone?: string | null; address?: string | null;
}, labels: PrintLabels & { code?: string }): PrintTerm[] {
  const row = (term: ReactNode, v: string | null | undefined, ltr = true): PrintTerm[] => {
    const value = v?.trim();
    return value ? [{ term, value: ltr ? <bdi dir="ltr">{value}</bdi> : <bdi>{value}</bdi> }] : [];
  };
  return [
    ...row(role, party.name, false), ...row(labels.code, party.code), ...row(labels.taxNumber, party.taxNumber), ...row(labels.commercialRegistration, party.commercialRegistration),
    ...row(labels.phone, party.phone), ...row(labels.address, party.address, false),
  ];
}

/** The amount in words under the totals, in the page's language (`both`: Arabic, then English); nothing when it cannot be written. */
export async function amountWords(amount: number | string, currency: WordsCurrency, opts: { both?: boolean } = {}): Promise<{ label: string; value: string }[]> {
  const langs = opts.both ? (["ar", "en"] as const) : [(await getLocale()) === "en" ? ("en" as const) : ("ar" as const)];
  return langs.flatMap((lang) => {
    const value = amountInWords(String(amount), currency, lang);
    return value ? [{ label: createTranslator({ locale: lang, messages: lang === "ar" ? arMessages : enMessages, namespace: "printDoc" })("inWords"), value }] : [];
  });
}
