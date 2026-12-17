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
export function HandOverDialog({ online, shiftOpen, unsent, syncing, reviewHref, held, stuck, heldCarts, shiftsHref, onCloseShift, onUpload, onRecheck, onSignOut, onClose }: {
  online: boolean;
  shiftOpen: boolean;
  /** documents of this device still to upload (pending or sending, and a refused shift open or close that holds the queue) */
  unsent: number;
  syncing: boolean;
  /** the POS review board, for a cashier who may resolve there what holds the queue */
  reviewHref: string | null;
  /** a refused shift open or close holds the queue (round 1, I2): no sign-out until a supervisor resolves it */
  held: boolean;
  /** why the queue stands still, when it does (protocol STUCK_CODES; round 1, minor 4) */
  stuck: string | null;
  /** carts parked on the device: cleared with the sign-out (D4) */
  heldCarts: number;
  /** «ورديات نقطة البيع», where a supervisor closes the shift online */
  shiftsHref: string | null;
  onCloseShift: () => void;
  onUpload: () => Promise<void>;
  /** asks the server again (a delta: a resolution on the board reaches the device) */
  onRecheck: () => Promise<void>;
  /** false = the sign-out failed */
  onSignOut: () => Promise<boolean>;
  onClose: () => void;
}) {
  const t = useTranslations("pos");
  const [busy, setBusy] = useState(false);
  const [failed, setFailed] = useState(false);
  const step = handOverStep({ online, shiftOpen, unsent, held });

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
        {/* M5: the shift is closed from here (the drawer panel no longer has it); a close needs no connection, so offline too */}
        {step === "offline" && shiftOpen ? (
          <>
            <Text>{t("handOver.closeOffline")}</Text>
            <Row><Button onClick={onCloseShift}>{t("handOver.closeShift")}</Button></Row>
          </>
        ) : null}
        {step === "held" ? (
          <>
            <Alert tone="error">{t("handOver.held")}</Alert>
            <Text>{t("handOver.heldWho")}</Text>
            {/* review M-d: the shift can still be closed here (a cashier's own close replaces a refused one: N6 rule F); the queue stays held */}
            {shiftOpen ? <Row><Button onClick={onCloseShift}>{t("handOver.closeShift")}</Button></Row> : null}
            <Row>
              <Button variant="primary" pending={busy} onClick={() => void act(async () => { await onRecheck(); await onUpload(); })}>{t("handOver.recheck")}</Button>
              {reviewHref ? <Link href={reviewHref} newTab>{t("openReview")}</Link> : null}
              {shiftsHref ? <Link href={shiftsHref} newTab>{t("foreignShift.openShifts")}</Link> : null}
            </Row>
          </>
        ) : null}
        {step === "close_shift" ? (
          <>
            <Text>{t("handOver.closeFirst")}</Text>
            <Row><Button variant="primary" onClick={onCloseShift}>{t("handOver.closeShift")}</Button></Row>
          </>
        ) : null}
        {step === "upload" ? (
          <>
            <Alert tone="warning">{syncing || busy ? t("handOver.uploading") : t("handOver.uploadFirst", { count: unsent })}</Alert>
            {stuck && !syncing && !busy && t.has(`stuck.${stuck}`) ? <Text>{t(`stuck.${stuck}`)}</Text> : null}
            <Row>
              <Button variant="primary" pending={syncing || busy} onClick={() => void act(onUpload)}>{t("handOver.retry")}</Button>
              {reviewHref ? <Link href={reviewHref} newTab>{t("openReview")}</Link> : null}
            </Row>
          </>
        ) : null}
        {step === "sign_out" ? (
          <>
            <Text>{t("handOver.ready")}</Text>
            {heldCarts > 0 ? <Text variant="meta">{t("handOver.cartsCleared", { count: heldCarts })}</Text> : null}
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
