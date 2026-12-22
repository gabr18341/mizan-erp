"use client";

import { useTranslations } from "next-intl";
import { useEffect, useState } from "react";
import { Button } from "@/components/ui/Button";
import { lazyRetry } from "@/components/ui/lazy-retry";

// opened rarely, on a posted entry only: its dialog is a part of its own, fetched once the page is ready (the first-load budget)
const ReverseJournalDialog = lazyRetry(() => import("./ReverseJournalDialog").then((m) => m.ReverseJournalDialog));

/** «اعكس القيد» on a posted manual entry. */
export function ReverseJournal({ companyId, entryId }: { companyId: string; entryId: string }) {
  const t = useTranslations("accounting.journals");
  const [open, setOpen] = useState(false);
  useEffect(() => ReverseJournalDialog.preload(), []);
  return (
    <>
      <Button variant="danger" onClick={() => setOpen(true)}>{t("reverse")}</Button>
      {open ? <ReverseJournalDialog companyId={companyId} entryId={entryId} onClose={() => setOpen(false)} /> : null}
    </>
  );
}
