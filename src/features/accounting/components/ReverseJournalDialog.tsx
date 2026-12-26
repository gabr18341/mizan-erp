"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import type { FormEvent } from "react";
import { useNegativeCash } from "@/components/NegativeCash";
import { FormDialog } from "@/components/ui/dialogs";
import { Textarea } from "@/components/ui/inputs";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { useKeepBranch } from "@/lib/hooks/useKeepBranch";
import { useNotify } from "@/lib/hooks/useNotify";
import { reverseJournalAction } from "../actions";

/** The dialog of «اعكس القيد» (ReverseJournal loads it): a reversing entry dated today, with a reason (journal_reverse; manual entries only). */
export function ReverseJournalDialog({ companyId, entryId, onClose }: { companyId: string; entryId: string; onClose: () => void }) {
  const t = useTranslations("accounting.journals");
  const c = useTranslations("common");
  const router = useRouter();
  const notify = useNotify();
  const keepBranch = useKeepBranch();
  const cash = useNegativeCash();
  const form = useActionForm(cash.ask(reverseJournalAction));

  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const res = await form.submit({ companyId, entryId, reason: String(new FormData(e.currentTarget).get("reason") ?? "") });
    if (res?.ok) {
      onClose();
      const d = res.data as { id?: string; number?: string } | null;
      notify.success(t("reversed"), { doc: d?.id && d.number ? { id: d.id, label: d.number, href: keepBranch(`/${companyId}/accounting/journals/${d.id}`) } : undefined });
      router.refresh();
    }
  }

  return (
    <>
    <FormDialog open title={t("reverse")} tone="danger" onClose={onClose} onSubmit={(e) => void onSubmit(e)} pending={form.pending} error={form.error} refusal={form.refusal}
      submitLabel={t("reverse")} cancelLabel={c("cancel")}>
      <Textarea label={t("reverseReason")} name="reason" required maxLength={400} error={form.fields.reason} />
    </FormDialog>
    {cash.dialog}
    </>
  );
}
