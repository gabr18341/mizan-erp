"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { FileInput } from "@/components/ui/FileInput";
import { Actions, Row, Stack } from "@/components/ui/layout";
import { List, ListItem } from "@/components/ui/List";
import { Text } from "@/components/ui/text";
import { Thumb } from "@/components/ui/Thumb";
import { shrinkTo } from "@/features/inventory/components/shrink-image";
import { day } from "@/features/sales/components/format";
import { openPending } from "@/features/sales/components/wa-window";
import type { ActionResult } from "@/lib/actions/result";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { withTimeout } from "@/lib/actions/with-timeout";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { DOCUMENT_FILE_ACCEPT, DOCUMENT_FILE_MAX_BYTES, DOCUMENT_FILES_MAX, DOCUMENT_IMAGE_AIM_BYTES, DOCUMENT_IMAGE_SIDE, fileSizeText } from "@/lib/inventory/document-file";
import type { AttachmentDocType, DocumentAttachment } from "@/types/attachments";
import { addAttachmentAction, openAttachmentAction, removeAttachmentAction } from "../actions";
import { attachmentError } from "./attachments-model";

/** A request lost on a dropped line can hang for minutes: each is waited for this long, then said to be lost. Every one of them may be sent again. Up to 2 MB: three minutes. */
const add = withTimeout(addAttachmentAction, 180_000);
const drop = withTimeout(removeAttachmentAction, 60_000);
const link = withTimeout(openAttachmentAction, 60_000);

/** What was chosen and is on its way: kept until it is an attachment, so «حاول مرة أخرى» sends the same file under the same id. */
type Chosen = { id: string; name: string; file: Blob };

export function AttachmentsPanel({ companyId, docType, docId, files, canAdd, canRemove }: {
  companyId: string; docType: AttachmentDocType; docId: string; files: DocumentAttachment[]; canAdd: boolean; canRemove: boolean;
}) {
  const t = useTranslations("attachments");
  const te = useTranslations("errors");
  const ui = useUiMessages();
  const router = useRouter();
  const [busy, setBusy] = useState<"making" | "sending" | "removing" | null>(null);
  const [opening, setOpening] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  /** the file the message is about, said under its own line; null = beside the chooser. On a phone the top of a long list is off the screen of who pressed. */
  const [about, setAbout] = useState<string | null>(null);
  const [done, setDone] = useState<"added" | "removed" | null>(null);
  const [again, setAgain] = useState<Chosen | null>(null);
  const [asking, setAsking] = useState<string | null>(null);
  const [shown, setShown] = useState<{ id: string; url: string } | null>(null);
  const running = useRef(false);

  function clean() { setError(null); setDone(null); setAgain(null); setAsking(null); setAbout(null); }
  /** One call at a time; a request that never answered says so (and that the page is older than the server, when that is why). */
  async function call(run: () => Promise<ActionResult<unknown>>): Promise<{ ok: boolean; lost?: boolean }> {
    try {
      const res = await run();
      if (!res.ok) setError(attachmentError(t, te, res));
      return { ok: res.ok, lost: !res.ok && res.code === "UNKNOWN" };
    } catch (e) {
      setError(isStaleActionError(e) ? te("staleVersion") : te("network"));
      return { ok: false, lost: true };
    }
  }

  async function send(c: Chosen) {
    if (running.current) return;
    running.current = true;
    clean();
    setBusy("sending");
    const form = new FormData();
    for (const [k, v] of Object.entries({ companyId, docType, docId, fileId: c.id, name: c.name })) form.set(k, v);
    form.set("file", c.file, "file");
    const res = await call(() => add(form));
    running.current = false;
    setBusy(null);
    if (res.ok) { setDone("added"); router.refresh(); }
    else if (res.lost) setAgain(c);
  }
  async function choose(file: File) {
    clean();
    // by its own first bytes: a phone may send a PDF without a type
    const pdf = (await file.slice(0, 5).text().catch(() => "")) === "%PDF-";
    if (!pdf) setBusy("making");
    const small = pdf ? file : await shrinkTo(file, DOCUMENT_IMAGE_SIDE, DOCUMENT_IMAGE_AIM_BYTES, DOCUMENT_FILE_MAX_BYTES).catch(() => null);
    setBusy(null);
    if (!small) return setError(t("unreadable"));
    if (small.size > DOCUMENT_FILE_MAX_BYTES) return setError(t("error.file_size"));
    await send({ id: crypto.randomUUID(), name: file.name, file: small });
  }
  async function remove(id: string) {
    if (running.current) return;
    running.current = true;
    clean();
    setAbout(id);
    setBusy("removing");
    const res = await call(() => drop({ companyId, id }));
    running.current = false;
    setBusy(null);
    if (res.ok) { setDone("removed"); setAbout(null); if (shown?.id === id) setShown(null); router.refresh(); }
  }
  /** A picture opens here, under its line; a PDF in a new tab, opened inside the press (a browser refuses one opened later). */
  async function open(f: DocumentAttachment) {
    if (opening) return;
    if (shown?.id === f.id) return setShown(null);
    clean();
    setAbout(f.id);
    const win = f.mime === "application/pdf" ? openPending() : null;
    setOpening(f.id);
    try {
      const res = await link({ companyId, id: f.id });
      if (!res.ok) {
        win?.close();
        setError(res.code === "NOT_FOUND" ? t("gone") : attachmentError(t, te, res));
      } else if (!win) setShown({ id: f.id, url: res.data.url });
      else if (!win.go(res.data.url)) setError(t("blocked"));
    } catch (e) {
      win?.close();
      setError(isStaleActionError(e) ? te("staleVersion") : te("network"));
    } finally {
      setOpening(null);
    }
  }

  const full = files.length >= DOCUMENT_FILES_MAX;
  const message = done ? <Alert tone="success">{t(done)}</Alert>
    : error ? <Alert tone="error" action={again ? <Button onClick={() => void send(again)}>{t("retry")}</Button> : undefined}><span data-testid="attachment-error">{error}</span></Alert> : null;
  return (
    <Stack>
      {files.length > 0 ? (
        <List>
          {files.map((f) => (
            <ListItem key={f.id} data-testid="attachment">
              <Stack>
                <Row>
                  <Text><bdi>{f.name}</bdi></Text>
                  <Text variant="meta"><bdi dir="ltr">{fileSizeText(f.size)}</bdi> · <bdi dir="ltr">{day(f.at)}</bdi>{f.by ? <> · <bdi dir="ltr">{f.by}</bdi></> : null}</Text>
                  <Actions>
                    <Button variant="ghost" icon="eye" pending={opening === f.id} pendingLabel={t("opening")} aria-label={t(shown?.id === f.id ? "hideOf" : "openOf", { name: f.name })} onClick={() => void open(f)}>{shown?.id === f.id ? t("hide") : t("open")}</Button>
                    {canRemove ? <Button variant="ghost" icon="trash" disabled={busy !== null} aria-label={t("removeOf", { name: f.name })} onClick={() => { clean(); setAsking(f.id); }}>{t("remove")}</Button> : null}
                  </Actions>
                </Row>
                {asking === f.id ? (
                  <Alert tone="warning" action={
                    <Actions>
                      <Button variant="danger" pending={busy === "removing"} onClick={() => void remove(f.id)}>{t("removeConfirm")}</Button>
                      <Button variant="ghost" onClick={() => setAsking(null)}>{t("keep")}</Button>
                    </Actions>
                  }>{t("removeQuestion")}</Alert>
                ) : null}
                {about === f.id ? message : null}
                {shown?.id === f.id ? <Thumb src={shown.url} alt={f.name} size="page" testId="attachment-image" /> : null}
              </Stack>
            </ListItem>
          ))}
        </List>
      ) : null}
      {files.some((f) => f.id === about) ? null : message}
      {canAdd && full ? <Text variant="meta">{t(canRemove ? "full" : "fullOnly", { max: DOCUMENT_FILES_MAX })}</Text> : null}
      {canAdd && !full ? (
        <FileInput messages={ui.file} label={t("add")} buttonLabel={t("choose")} accept={DOCUMENT_FILE_ACCEPT} loadingHint={t("loading")} acceptHint={t("hint", { max: DOCUMENT_FILES_MAX })}
          disabled={busy !== null} statusText={busy === "making" ? t("making") : busy === "sending" ? t("sending") : ""} statusTestId="attachment-status" onFile={(f) => void choose(f)} />
      ) : null}
    </Stack>
  );
}
