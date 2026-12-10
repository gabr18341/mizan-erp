"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Dialog } from "@/components/ui/Dialog";
import { Row, Stack } from "@/components/ui/layout";
import { Link } from "@/components/ui/Link";
import { Text } from "@/components/ui/text";
import { handOverStep } from "@/pos/hand-over";

/**
 * «سلّم الوردية / خروج» (owner decision O41, nav N4b): the one way another cashier comes to this till. In order: no connection → it says
 * hand-over needs one and the cashier may keep selling; the shift still open → «أقفل الوردية» (the close dialog, then the Z report, then
 * back here); documents not uploaded → «ارفع المبيعات أولاً» with how many and «ارفع الآن»; nothing left → «اخرج» (sign out; the sign-in
 * page brings the next account back to this till). Signing out with unsent documents is not possible from here.
 */
export function HandOverDialog({ online, shiftOpen, unsent, syncing, reviewHref, onCloseShift, onUpload, onSignOut, onClose }: {
  online: boolean;
  shiftOpen: boolean;
  /** documents of this device still to upload (pending or sending) */
  unsent: number;
  syncing: boolean;
  /** the POS review board, for a cashier who may resolve there what holds the queue */
  reviewHref: string | null;
  onCloseShift: () => void;
  onUpload: () => Promise<void>;
  /** false = the sign-out failed */
  onSignOut: () => Promise<boolean>;
  onClose: () => void;
}) {
  const t = useTranslations("pos");
  const [busy, setBusy] = useState(false);
  const [failed, setFailed] = useState(false);
  const step = handOverStep({ online, shiftOpen, unsent });

  async function act(fn: () => Promise<unknown>) {
    setBusy(true);
    try {
      await fn();
    } finally {
      setBusy(false);
    }
  }

  return (
    <Dialog open onClose={onClose} title={t("handOver.title")} closeLabel={t("handOver.close")} dismissible={!busy}>
      <Stack>
        <Text>{t("handOver.intro")}</Text>
        {step === "offline" ? <Alert tone="warning">{t("handOver.offline")}</Alert> : null}
        {step === "close_shift" ? (
          <>
            <Text>{t("handOver.closeFirst")}</Text>
            <Row><Button variant="primary" onClick={onCloseShift}>{t("handOver.closeShift")}</Button></Row>
          </>
        ) : null}
        {step === "upload" ? (
          <>
            <Alert tone="warning">{syncing || busy ? t("handOver.uploading") : t("handOver.uploadFirst", { count: unsent })}</Alert>
            <Row>
              <Button variant="primary" pending={syncing || busy} onClick={() => void act(onUpload)}>{t("handOver.retry")}</Button>
              {reviewHref ? <Link href={reviewHref} newTab>{t("openReview")}</Link> : null}
            </Row>
          </>
        ) : null}
        {step === "sign_out" ? (
          <>
            <Text>{t("handOver.ready")}</Text>
            {failed ? <Alert tone="error">{t("handOver.signOutFailed")}</Alert> : null}
            <Row>
              <Button variant="primary" pending={busy} onClick={() => void act(async () => setFailed(!(await onSignOut())))}>{t("handOver.signOut")}</Button>
            </Row>
          </>
        ) : null}
        <Row><Button onClick={onClose} disabled={busy}>{t("handOver.close")}</Button></Row>
      </Stack>
    </Dialog>
  );
}
