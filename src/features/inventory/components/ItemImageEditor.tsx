"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useState } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { FileInput } from "@/components/ui/FileInput";
import { Actions, Stack } from "@/components/ui/layout";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { removeItemImageAction, setItemImageAction } from "../actions";
import { shrinkImage } from "./shrink-image";

/** Choosing, replacing and removing an item's picture (fetched only for who manages items). The picture itself is drawn by the card around it. */
export function ItemImageEditor({ companyId, itemId, has }: { companyId: string; itemId: string; has: boolean }) {
  const t = useTranslations("inventory.item.image");
  const ui = useUiMessages();
  const router = useRouter();
  const upload = useActionForm(setItemImageAction);
  const remove = useActionForm(removeItemImageAction);
  const [making, setMaking] = useState(false);
  const [unreadable, setUnreadable] = useState(false);
  const [done, setDone] = useState<"saved" | "removed" | null>(null);
  const [confirming, setConfirming] = useState(false);
  const busy = making || upload.pending || remove.pending;

  async function onFile(file: File) {
    setDone(null);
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
    const res = await upload.submit(form);
    if (res?.ok) { setDone("saved"); router.refresh(); }
  }
  async function onRemove() {
    const res = await remove.submit({ companyId, itemId });
    setConfirming(false);
    if (res?.ok) { setDone("removed"); router.refresh(); }
  }

  return (
    <Stack>
      {done ? <Alert tone="success">{t(done)}</Alert> : null}
      {unreadable ? <Alert tone="error">{t("unreadable")}</Alert> : null}
      {upload.error ? <Alert tone="error">{upload.error}</Alert> : null}
      {remove.error ? <Alert tone="error">{remove.error}</Alert> : null}
      <FileInput messages={ui.file} label={has ? t("replace") : t("add")} buttonLabel={t("choose")} accept="image/*" loadingHint={t("loading")} acceptHint={t("hint")}
        disabled={busy} statusText={busy && !remove.pending ? t("working") : ""} statusTestId="item-image-status" onFile={(f) => void onFile(f)} />
      {has ? (
        confirming ? (
          <Alert tone="warning" action={
            <Actions>
              <Button variant="danger" pending={remove.pending} onClick={() => void onRemove()}>{t("removeConfirm")}</Button>
              <Button variant="ghost" disabled={remove.pending} onClick={() => setConfirming(false)}>{t("keep")}</Button>
            </Actions>
          }>{t("removeQuestion")}</Alert>
        ) : <Actions><Button variant="ghost" disabled={busy} onClick={() => { setDone(null); setConfirming(true); }}>{t("remove")}</Button></Actions>
      ) : null}
    </Stack>
  );
}
