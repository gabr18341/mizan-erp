"use client";

import { useTranslations } from "next-intl";
import { Button } from "@/components/ui/Button";
import { Row } from "@/components/ui/layout";
import { printHtml } from "@/pos/print/print-frame";
import { zA4Html, zHtml } from "@/pos/print/z";

/**
 * «اطبع 80 ملم» (the receipt printer, as the till prints its Z) and «اطبع A4»: the figures the page shows, already formatted. No logo here
 * (the till's Z prints the device's copy): the shifts page has no logo path to hand to companyLogoAction without a new read.
 */
export function ZPrint({ title, subtitle, rows }: { title: string; subtitle: string; rows: { term: string; value: string }[] }) {
  const t = useTranslations("sales.posShifts");
  const lang = () => (document.documentElement.lang === "en" ? "en" : "ar");
  return (
    <Row>
      <Button onClick={() => void printHtml(zHtml(title, [{ term: subtitle, value: "" }, ...rows], lang()))}>{t("print80")}</Button>
      <Button onClick={() => void printHtml(zA4Html(title, subtitle, rows, lang()))}>{t("printA4")}</Button>
    </Row>
  );
}
