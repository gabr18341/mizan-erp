"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import { ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Row, Stack } from "@/components/ui/layout";
import { Text } from "@/components/ui/text";
import { isStaleActionError } from "@/lib/actions/stale-action";
import type { ShareDocType } from "@/types/sales";
import { useNotify } from "@/lib/hooks/useNotify";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { revokeShareAction } from "../actions";

/**
 * «ألغِ الرابط» (nav N4b item 9, share_link_revoke): every link of this document already sent (WhatsApp, a printed QR, the till's receipt)
 * stops opening the document at once; sending the document again makes a new link. Asked once more before it is done.
 */
export function RevokeShareLink({ companyId, docType, docId }: { companyId: string; docType: ShareDocType; docId: string }) {
  const t = useTranslations("sales.share.revoke");
  const notify = useNotify();
  const [confirming, setConfirming] = useState(false);
  const [pending, setPending] = useState(false);
  const [error, setError] = useErrorState<string | null>(null);

  async function revoke() {
    setPending(true);
    setError(null);
    try {
      const res = await revokeShareAction({ companyId, docType, docId });
      if (res.ok) { if (res.data.revoked > 0) notify.success(t("done")); else notify.warning(t("none"), null); }
      else setError(res.code === "NOT_FOUND" ? t("notFound") : t("failed"));
    } catch (e) {
      setError(isStaleActionError(e) ? t("stale") : t("failed"));
    } finally {
      setPending(false);
      setConfirming(false);
    }
  }

  return (
    <Stack>
      <ErrorAlert error={error} />
      <Text variant="meta">{t("hint")}</Text>
      <Row><Button onClick={() => setConfirming(true)}>{t("button")}</Button></Row>
      <ConfirmDialog open={confirming} title={t("button")} tone="danger" onClose={() => setConfirming(false)} onConfirm={() => void revoke()} confirmLabel={t("confirmButton")} cancelLabel={t("cancel")} pending={pending}>
        <Text>{t("confirm")}</Text>
      </ConfirmDialog>
    </Stack>
  );
}
