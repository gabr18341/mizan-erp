"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useState } from "react";
import { ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { FileInput } from "@/components/ui/FileInput";
import { Actions, Stack } from "@/components/ui/layout";
import { postForm } from "@/lib/actions/post-form";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { Text } from "@/components/ui/text";
import { useNotify } from "@/lib/hooks/useNotify";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { shrinkImage } from "./shrink-image";

/** about 100 KB: a minute is enough on the slowest line that works at all */
const WAIT_MS = 60_000;
const send = (form: FormData) => postForm<unknown>("/api/inventory/item-image/set", form, WAIT_MS);
const drop = (ref: { companyId: string; itemId: string }) => postForm<unknown>("/api/inventory/item-image/remove", ref, WAIT_MS);

/** Choosing, replacing and removing an item's picture (fetched only for who manages items). The picture itself is drawn by the card around it. */
export function ItemImageEditor({ companyId, itemId, has }: { companyId: string; itemId: string; has: boolean }) {
  const t = useTranslations("inventory.item.image");
  const ui = useUiMessages();
  const router = useRouter();
  const notify = useNotify();
  const upload = useActionForm(send, { failOffline: true });
  const remove = useActionForm(drop, { failOffline: true });
  /** the picture that did not reach the server: «try again» sends it, already made small */
  const [unsent, setUnsent] = useState<FormData | null>(null);
  const [making, setMaking] = useState(false);
  const [unreadable, setUnreadable] = useErrorState(false);
  const [confirming, setConfirming] = useState(false);
  const busy = making || upload.pending || remove.pending;

  async function onFile(file: File) {
    setUnsent(null);
    setConfirming(false);
    setUnreadable(false);
    setMaking(true);
    const small = await shrinkImage(file).catch(() => null);
    setMaking(false);
    if (!small) { setUnreadable(true); return; }
    const form = new FormData();
    form.set("companyId", companyId);
    form.set("itemId", itemId);
    form.set("image", small.image, "image");
    form.set("thumb", small.thumb, "thumb");
    await sendPicture(form);
  }
  async function sendPicture(form: FormData) {
    const res = await upload.submit(form);
    setUnsent(res ? null : form); // no answer: the network. A refusal is not sent again as it is
    if (res?.ok) { notify.success(t("saved")); router.refresh(); }
  }
  async function onRemove() {
    const res = await remove.submit({ companyId, itemId });
    setConfirming(false);
    if (res?.ok) { notify.success(t("removed")); router.refresh(); }
  }

  return (
    <Stack>
      <ErrorAlert error={unreadable ? t("unreadable") : null} />
      <ErrorAlert error={upload.error} action={unsent && !busy ? <Button onClick={() => void sendPicture(unsent)}>{t("again")}</Button> : undefined} />
      <ErrorAlert error={remove.error} />
      <FileInput messages={ui.file} label={has ? t("replace") : t("add")} buttonLabel={t("choose")} accept="image/*" loadingHint={t("loading")} acceptHint={t("hint")}
        disabled={busy} statusText={busy && !remove.pending ? t("working") : ""} statusTestId="item-image-status" onFile={(f) => void onFile(f)} />
      {has ? <Actions><Button variant="ghost" disabled={busy} onClick={() => setConfirming(true)}>{t("remove")}</Button></Actions> : null}
      <ConfirmDialog open={confirming} title={t("remove")} tone="danger" onClose={() => setConfirming(false)} onConfirm={() => void onRemove()} confirmLabel={t("removeConfirm")} cancelLabel={t("keep")} pending={remove.pending}>
        <Text>{t("removeQuestion")}</Text>
      </ConfirmDialog>
    </Stack>
  );
}
