"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import { Button } from "@/components/ui/Button";
import { Row } from "@/components/ui/layout";
import { companyLogoAction } from "@/features/platform/actions";
import { tillLogo } from "@/features/pos/components/till-transport";
import { logoDataUrl } from "@/pos/logo-data";
import { printHtml } from "@/pos/print/print-frame";
import { zA4Html, zHtml } from "@/pos/print/z";

/** The logo as the print frame takes it; none when there is none, when it cannot be read, or when it takes longer than 3 seconds. */
export async function zLogo(companyId: string, path: string | null, wait = 3000): Promise<string | null> {
  if (!path) return null;
  const read = tillLogo(companyId, companyLogoAction)(path).then(logoDataUrl).catch(() => null);
  return Promise.race([read, new Promise<null>((r) => setTimeout(() => r(null), wait))]);
}

/**
 * «اطبع 80 ملم» (the receipt printer, as the till prints its Z) and «اطبع A4»: the figures the page shows, already formatted, under the
 * company's logo (owner, 2026-12-23: every document printed inside the app). The logo is read at the first print, not with the page.
 */
export function ZPrint({ companyId, logoPath, title, subtitle, rows }: {
  companyId: string; /** companies.logo_path; null = no logo uploaded */ logoPath: string | null;
  title: string; subtitle: string; rows: { term: string; value: string }[];
}) {
  const t = useTranslations("sales.posShifts");
  const [busy, setBusy] = useState(false);
  const lang = () => (document.documentElement.lang === "en" ? "en" : "ar");
  async function print(html: (logo: string | null) => string) {
    if (busy) return;
    setBusy(true);
    try {
      await printHtml(html(await zLogo(companyId, logoPath)));
    } finally {
      setBusy(false);
    }
  }
  return (
    <Row>
      <Button disabled={busy} onClick={() => void print((logo) => zHtml(title, [{ term: subtitle, value: "" }, ...rows], lang(), logo))}>{t("print80")}</Button>
      <Button disabled={busy} onClick={() => void print((logo) => zA4Html(title, subtitle, rows, lang(), logo))}>{t("printA4")}</Button>
    </Row>
  );
}
