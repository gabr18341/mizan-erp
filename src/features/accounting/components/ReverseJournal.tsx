"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useState } from "react";
import type { FormEvent } from "react";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Dialog } from "@/components/ui/Dialog";
import { FixLink } from "@/components/ui/FixLink";
import { Field } from "@/components/ui/Field";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { reverseJournalAction } from "../actions";

/** «اعكس القيد»: a reversing entry dated today, with a reason (journal_reverse; manual entries only). */
export function ReverseJournal({ companyId, entryId }: { companyId: string; entryId: string }) {
  const t = useTranslations("accounting.journals");
  const c = useTranslations("common");
  const router = useRouter();
  const form = useActionForm(reverseJournalAction);
  const [open, setOpen] = useState(false);

  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const res = await form.submit({ companyId, entryId, reason: String(new FormData(e.currentTarget).get("reason") ?? "") });
    if (res?.ok) {
      setOpen(false);
      router.refresh();
    }
  }

  return (
    <>
      <Button variant="danger" onClick={() => setOpen(true)}>{t("reverse")}</Button>
      <Dialog open={open} onClose={() => setOpen(false)} title={t("reverse")} closeLabel={c("cancel")}>
        <form onSubmit={onSubmit} className="mz-stack">
          {form.error ? <Banner tone="error" action={<FixLink refusal={form.refusal} />}>{form.error}</Banner> : null}
          <Field as="textarea" label={t("reverseReason")} name="reason" required maxLength={400} error={form.fields.reason} />
          <div className="mz-row">
            <Button variant="danger" type="submit" disabled={form.pending}>{t("reverse")}</Button>
          </div>
        </form>
      </Dialog>
    </>
  );
}
