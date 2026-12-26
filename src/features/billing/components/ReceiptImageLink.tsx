"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import { ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Stack } from "@/components/ui/layout";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { openPending } from "@/features/sales/components/wa-window";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { openSubscriptionReceiptAction } from "../actions";

/**
 * «افتح الصورة»: a request's transfer receipt image in a new tab (the sales AttachmentLink pattern: the tab opens inside the click, the
 * 60-second signed address follows). The storage policy decides: the company's settings managers and platform admins only.
 */
export function ReceiptImageLink({ path }: { path: string }) {
  const t = useTranslations("sales.attachmentView");
  const te = useTranslations("errors");
  const [pending, setPending] = useState(false);
  const [error, setError] = useErrorState<string | null>(null);

  async function open() {
    if (pending) return;
    setError(null);
    const win = openPending();
    setPending(true);
    try {
      const res = await openSubscriptionReceiptAction(path);
      if (!res.ok) {
        win.close();
        return setError(res.code === "NOT_FOUND" ? t("unavailable") : t("failed"));
      }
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
