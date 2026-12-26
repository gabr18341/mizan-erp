"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import { ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Stack } from "@/components/ui/layout";
import { isStaleActionError } from "@/lib/actions/stale-action";
import type { AttachmentRef } from "@/types/sales";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { openPaymentAttachmentAction } from "../actions";
import { openPending } from "./wa-window";

/**
 * «افتح الصورة»: the receipt image of a bank payment or a receipt, in a new tab. The tab opens inside the click (before the link is fetched), as
 * in ShareActions, and gets the 60-second signed address after; a refused browser window shows nothing wrong, only the sentence to try again.
 * «الصورة غير متاحة» = no image, or the document is not this member's branch (the server does not tell the two apart).
 */
export function AttachmentLink({ companyId, attachment }: { companyId: string; attachment: AttachmentRef }) {
  const t = useTranslations("sales.attachmentView");
  const te = useTranslations("errors");
  const [pending, setPending] = useState(false);
  const [error, setError] = useErrorState<string | null>(null);

  async function open() {
    if (pending) return;
    setError(null);
    const win = openPending(); // before any await: the click's gesture is still alive
    setPending(true);
    try {
      const res = await openPaymentAttachmentAction(companyId, attachment);
      if (!res.ok) {
        win.close();
        return setError(res.code === "NOT_FOUND" ? t("unavailable") : t("failed"));
      }
      // the opener is cut by hand in openPending (the noopener feature would make window.open return null, and the handle is needed)
      if (!win.go(res.data.url)) setError(t("blocked"));
    } catch (e) {
      win.close();
      setError(isStaleActionError(e) ? te("staleVersion") : t("failed"));
    } finally {
      setPending(false);
    }
  }

  return (
    <Stack>
      <Button type="button" icon="eye" pending={pending} pendingLabel={t("opening")} onClick={() => void open()}>{t("open")}</Button>
      <ErrorAlert error={error} />
    </Stack>
  );
}
