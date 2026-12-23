import type { ReactNode } from "react";
import { createTranslator } from "next-intl";
import { getLocale, getTranslations } from "next-intl/server";
import arMessages from "@/i18n/ar.json";
import enMessages from "@/i18n/en.json";
import type { PrintLabels } from "@/components/ui/PrintDocument";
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
  const label = (k: "taxNumber" | "commercialRegistration" | "printedBy") => (both ? `${tAr(k)} · ${tEn(k)}` : t(k));
  return {
    company: printCompany(source, { en: locale === "en", both, branch: opts.branch }),
    logo,
    labels: { taxNumber: label("taxNumber"), commercialRegistration: label("commercialRegistration") },
    footer: label("printedBy"),
  };
}

/**
 * A party's tax number and commercial registration as lines of its box on a printed document (M7: the document's snapshot first, as the
 * repositories' partyShown gives them), labelled like the letterhead's. None when neither is set.
 */
export function partyLines(identity: { taxNumber?: string | null; commercialRegistration?: string | null } | null | undefined, labels: PrintLabels): ReactNode[] {
  const lines: ReactNode[] = [];
  const tax = identity?.taxNumber?.trim();
  const cr = identity?.commercialRegistration?.trim();
  if (tax) lines.push(<>{labels.taxNumber}: <bdi dir="ltr">{tax}</bdi></>);
  if (cr) lines.push(<>{labels.commercialRegistration}: <bdi dir="ltr">{cr}</bdi></>);
  return lines;
}

/** The amount in words under the totals, in the page's language (`both`: Arabic, then English); nothing when it cannot be written. */
export async function amountWords(amount: number | string, currency: WordsCurrency, opts: { both?: boolean } = {}): Promise<{ label: string; value: string }[]> {
  const langs = opts.both ? (["ar", "en"] as const) : [(await getLocale()) === "en" ? ("en" as const) : ("ar" as const)];
  return langs.flatMap((lang) => {
    const value = amountInWords(String(amount), currency, lang);
    return value ? [{ label: createTranslator({ locale: lang, messages: lang === "ar" ? arMessages : enMessages, namespace: "printDoc" })("inWords"), value }] : [];
  });
}
