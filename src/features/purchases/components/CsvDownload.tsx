"use client";

import { useTranslations } from "next-intl";
import { Button } from "@/components/ui/Button";
import { csvText } from "@/lib/export/csv";

/** A table as a CSV file made in the browser by the shared builder (UTF-8 with a BOM, formula-safe cells): the report's rows exactly as shown, no new read. */
export function CsvDownload({ fileName, header, rows }: { fileName: string; header: string[]; rows: (string | number)[][] }) {
  const t = useTranslations("purchases.reports");
  function download() {
    const text = csvText(header, rows);
    const url = URL.createObjectURL(new Blob([text], { type: "text/csv;charset=utf-8" }));
    const a = document.createElement("a");
    a.href = url;
    a.download = fileName;
    a.click();
    URL.revokeObjectURL(url);
  }
  return <Button type="button" icon="fileOut" onClick={download}>{t("csv")}</Button>;
}
