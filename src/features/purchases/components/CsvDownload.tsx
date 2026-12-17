"use client";

import { useTranslations } from "next-intl";
import { Button } from "@/components/ui/Button";

const quote = (s: string) => (/[",\n\r;]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s);

/** A table as a CSV file made in the browser (UTF-8 with a BOM, so Excel opens Arabic): the report's rows exactly as shown, no new read. */
export function CsvDownload({ fileName, header, rows }: { fileName: string; header: string[]; rows: (string | number)[][] }) {
  const t = useTranslations("purchases.reports");
  function download() {
    const text = "\uFEFF" + [header, ...rows.map((r) => r.map(String))].map((r) => r.map(quote).join(",")).join("\r\n") + "\r\n";
    const url = URL.createObjectURL(new Blob([text], { type: "text/csv;charset=utf-8" }));
    const a = document.createElement("a");
    a.href = url;
    a.download = fileName;
    a.click();
    URL.revokeObjectURL(url);
  }
  return <Button type="button" icon="fileOut" onClick={download}>{t("csv")}</Button>;
}
