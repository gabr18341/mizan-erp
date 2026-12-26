"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { Fragment, useRef, useState } from "react";
import type { ReactNode } from "react";
import { Alert, ErrorAlert, PageState } from "@/components/ui/Alert";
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
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { DOCUMENT_FILE_ACCEPT, DOCUMENT_FILE_MAX_BYTES, DOCUMENT_FILES_MAX, DOCUMENT_IMAGE_AIM_BYTES, DOCUMENT_IMAGE_READABLE, DOCUMENT_IMAGE_SIDE, fileSizeText } from "@/lib/inventory/document-file";
import type { AttachmentDocType, DocumentAttachment } from "@/types/attachments";
import { useNotify } from "@/lib/hooks/useNotify";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { attachmentLink, attachmentList, removeAttachment, sendAttachment } from "../requests";
import { attachmentError } from "./attachments-model";

/** A chosen file on its way, kept until it is an attachment: «try again», or the same file chosen again, sends it under the same id, which makes one row. */
type Chosen = { id: string; name: string; /** as it was chosen */ from: File; /** as it is sent */ file: Blob };
/** One whose answer never came, and why; it stays until it is used or the list shows the file. */
type Lost = Chosen & { why: string };

/** The same file chosen again: by its bytes (a phone may give it another name or time). */
async function sameFile(a: File, b: File): Promise<boolean> {
  if (a.size !== b.size) return false;
  try {
    const [x, y] = (await Promise.all([a.arrayBuffer(), b.arrayBuffer()])).map((v) => new Uint8Array(v));
    return x.every((v, i) => v === y[i]);
  } catch {
    return a.name === b.name && a.lastModified === b.lastModified;
  }
}

export function AttachmentsPanel({ companyId, docType, docId, files: given, canAdd, canRemove }: {
  companyId: string; docType: AttachmentDocType; docId: string; files: DocumentAttachment[]; canAdd: boolean; canRemove: boolean;
}) {
  const t = useTranslations("attachments");
  const te = useTranslations("errors");
  const ui = useUiMessages();
  const router = useRouter();
  const [busy, setBusy] = useState<"making" | "sending" | "removing" | null>(null);
  const [opening, setOpening] = useState<string | null>(null);
  /** said beside the chooser: what was added or removed, or why a file is not taken */
  const notify = useNotify();
  const [error, setError] = useErrorState<string | null>(null);
  /** said under one file's own line. On a phone the top of a long list is off the screen of who pressed. */
  const [about, setAbout] = useState<{ id: string; error: string } | null>(null);
  const [lost, setLost] = useState<Lost[]>([]);
  /** a picture that can no longer be read once it is small: added only when the member says so */
  const [unclear, setUnclear] = useState<Chosen | null>(null);
  const [asking, setAsking] = useState<string | null>(null);
  const [shown, setShown] = useState<{ id: string; url: string } | null>(null);
  const running = useRef(false);
  /** the list as it was read after a lost answer, until the page brings one of its own */
  const [read, setRead] = useState<{ over: DocumentAttachment[]; files: DocumentAttachment[] } | null>(null);
  const files = read?.over === given ? read.files : given;
  // the answer was lost and the file is there after all: nothing to send again
  const missing = lost.filter((l) => !files.some((f) => f.fileId === l.id));

  /** One write at a time. null = no answer came: what it did may stand, so the list is read again (reread). The page is refreshed only when the server has just answered. */
  async function call(step: "sending" | "removing", run: () => Promise<ActionResult<unknown>>): Promise<ActionResult<unknown> | null> {
    running.current = true;
    setBusy(step);
    const res = await run().catch(() => null);
    running.current = false;
    setBusy(null);
    if (res?.ok) router.refresh();
    return res;
  }
  /** After an answer that was lost. No line: nothing happens, and what is on the screen stays. */
  async function reread(): Promise<DocumentAttachment[] | null> {
    const now = await attachmentList({ companyId, docType, docId }).catch(() => null);
    if (!now?.ok) return null;
    setRead({ over: given, files: now.data });
    return now.data;
  }

  async function send(c: Chosen) {
    if (running.current) return;
    setError(null);
    setUnclear(null);
    const res = await call("sending", () => sendAttachment({ companyId, docType, docId, fileId: c.id, name: c.name, file: c.file }));
    const others = (l: Lost[]) => l.filter((x) => x.id !== c.id);
    if (!res || (!res.ok && res.code === "UNKNOWN")) {
      setLost((l) => [...others(l), { ...c, why: res ? attachmentError(t, te, res)! : te("network") }]);
      // only the answer was lost: the file is there
      if ((await reread())?.some((x) => x.fileId === c.id)) notify.success(t("added"));
    } else {
      setLost(others);
      if (res.ok) notify.success(t("added"));
      else setError(attachmentError(t, te, res)!);
    }
  }
  async function choose(file: File) {
    setError(null);
    setUnclear(null);
    for (const l of lost) {
      if (!(await sameFile(l.from, file))) continue;
      if (missing.includes(l)) return send(l);
      setLost((x) => x.filter((y) => y.id !== l.id));
      return void notify.success(t("added")); // it arrived the first time
    }
    // by its own first bytes: a phone may send a PDF without a type
    const pdf = (await file.slice(0, 5).text().catch(() => "")) === "%PDF-";
    if (!pdf) setBusy("making");
    const small = pdf ? { image: file, cutTo: null } : await shrinkTo(file, DOCUMENT_IMAGE_SIDE, DOCUMENT_IMAGE_AIM_BYTES, DOCUMENT_FILE_MAX_BYTES).catch(() => null);
    setBusy(null);
    if (!small) return setError(t("unreadable"));
    if (small.image.size > DOCUMENT_FILE_MAX_BYTES) return setError(t("error.file_size"));
    const chosen = { id: crypto.randomUUID(), name: file.name, from: file, file: small.image };
    if (small.cutTo !== null && small.cutTo < DOCUMENT_IMAGE_READABLE) return setUnclear(chosen);
    await send(chosen);
  }
  async function remove(f: DocumentAttachment) {
    if (running.current) return;
    setError(null);
    setAbout(null);
    const res = await call("removing", () => removeAttachment({ companyId, id: f.id }));
    setAsking(null);
    if (!res?.ok) {
      setAbout({ id: f.id, error: res ? attachmentError(t, te, res)! : te("network") });
      if (res && res.code !== "UNKNOWN") return;
      const now = await reread();
      if (!now || now.some((x) => x.id === f.id)) return;
      setAbout((a) => (a?.id === f.id ? null : a)); // it was removed: only the answer was lost
    }
    setLost((l) => l.filter((x) => x.id !== f.fileId)); // chosen again after this, it is another file
    notify.success(t("removed"));
    if (shown?.id === f.id) setShown(null);
  }
  /** A picture opens here, under its line; a PDF in a new tab, opened inside the press (a browser refuses one opened later). */
  async function open(f: DocumentAttachment) {
    if (opening) return;
    if (shown?.id === f.id) return setShown(null);
    setAbout(null);
    const win = f.mime === "application/pdf" ? openPending() : null;
    setOpening(f.id);
    const res = await attachmentLink({ companyId, id: f.id }).catch(() => null);
    setOpening(null);
    if (!res?.ok) {
      win?.close();
      setAbout({ id: f.id, error: !res ? te("network") : res.code === "NOT_FOUND" ? t("gone") : attachmentError(t, te, res)! });
    } else if (!win) setShown({ id: f.id, url: res.data.url });
    else if (!win.go(res.data.url)) setAbout({ id: f.id, error: t("blocked") });
  }

  const asked = files.find((f) => f.id === asking);
  const full = files.length >= DOCUMENT_FILES_MAX;
  const wrong = (error: string, action?: ReactNode) => <PageState tone="error" action={action}><span data-testid="attachment-error">{error}</span></PageState>;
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
                    {canRemove ? <Button variant="ghost" icon="trash" disabled={busy !== null} aria-label={t("removeOf", { name: f.name })} onClick={() => { setAbout(null); setAsking(f.id); }}>{t("remove")}</Button> : null}
                  </Actions>
                </Row>
                {about?.id === f.id ? wrong(about.error) : null}
                {shown?.id === f.id ? <Thumb src={shown.url} alt={f.name} size="page" testId="attachment-image" /> : null}
              </Stack>
            </ListItem>
          ))}
        </List>
      ) : null}
      <ConfirmDialog open={asked !== undefined} title={asked ? t("removeOf", { name: asked.name }) : ""} tone="danger" onClose={() => setAsking(null)} onConfirm={() => { if (asked) void remove(asked); }}
        confirmLabel={t("removeConfirm")} cancelLabel={t("keep")} pending={busy === "removing"}>
        <Text>{t("removeQuestion")}</Text>
      </ConfirmDialog>
      {about && !files.some((f) => f.id === about.id) ? wrong(about.error) : null}
      <ErrorAlert error={error} testId="attachment-error" />
      {missing.map((l) => (
        <Fragment key={l.id}>
          {wrong(missing.length > 1 ? `${l.name}: ${l.why}` : l.why, canAdd && !full ? <Button disabled={busy !== null} onClick={() => void send(l)}>{t("retry")}</Button> : undefined)}
        </Fragment>
      ))}
      {unclear ? (
        <Alert tone="warning" action={
          <Actions>
            <Button disabled={busy !== null} onClick={() => void send(unclear)}>{t("addAnyway")}</Button>
            <Button variant="ghost" onClick={() => setUnclear(null)}>{t("chooseOther")}</Button>
          </Actions>
        }>{t("unclear")}</Alert>
      ) : null}
      {canAdd && full ? <Text variant="meta">{t(canRemove ? "full" : "fullOnly", { max: DOCUMENT_FILES_MAX })}</Text> : null}
      {canAdd && !full ? (
        <FileInput messages={ui.file} label={t("add")} buttonLabel={t("choose")} accept={DOCUMENT_FILE_ACCEPT} loadingHint={t("loading")} acceptHint={t("hint", { max: DOCUMENT_FILES_MAX })}
          disabled={busy !== null} statusText={busy === "making" ? t("making") : busy === "sending" ? t("sending") : ""} statusTestId="attachment-status" onFile={(f) => void choose(f)} />
      ) : null}
    </Stack>
  );
}
