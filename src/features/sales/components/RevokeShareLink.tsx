"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Row, Stack } from "@/components/ui/layout";
import { Text } from "@/components/ui/text";
import { isStaleActionError } from "@/lib/actions/stale-action";
import type { ShareDocType } from "@/types/sales";
import { revokeShareAction } from "../actions";

/**
 * «ألغِ الرابط» (nav N4b item 9, share_link_revoke): every link of this document already sent (WhatsApp, a printed QR, the till's receipt)
 * stops opening the document at once; sending the document again makes a new link. Asked once more before it is done.
 */
export function RevokeShareLink({ companyId, docType, docId }: { companyId: string; docType: ShareDocType; docId: string }) {
  const t = useTranslations("sales.share.revoke");
  const [confirming, setConfirming] = useState(false);
  const [pending, setPending] = useState(false);
  const [done, setDone] = useState<number | null>(null);
  const [error, setError] = useState<string | null>(null);

  async function revoke() {
    setPending(true);
    setError(null);
    try {
      const res = await revokeShareAction({ companyId, docType, docId });
      if (res.ok) setDone(res.data.revoked);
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
      {done !== null ? <Alert tone={done > 0 ? "success" : "info"}>{done > 0 ? t("done") : t("none")}</Alert> : null}
      {error ? <Alert tone="error">{error}</Alert> : null}
      {confirming ? (
        <>
          <Alert tone="warning">{t("confirm")}</Alert>
          <Row>
            <Button variant="danger" pending={pending} onClick={() => void revoke()}>{t("confirmButton")}</Button>
            <Button onClick={() => setConfirming(false)} disabled={pending}>{t("cancel")}</Button>
          </Row>
        </>
      ) : (
        <>
          <Text variant="meta">{t("hint")}</Text>
          <Row><Button onClick={() => { setDone(null); setConfirming(true); }}>{t("button")}</Button></Row>
        </>
      )}
    </Stack>
  );
}
