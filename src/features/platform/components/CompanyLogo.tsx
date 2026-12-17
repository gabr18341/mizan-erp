"use client";

import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useState } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { FileInput } from "@/components/ui/FileInput";
import { Actions, Stack } from "@/components/ui/layout";
import { Heading, Text } from "@/components/ui/text";
import type { ActionResult } from "@/lib/actions/result";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { removeCompanyLogoAction, uploadCompanyLogoAction } from "../actions";
import { LOGO_TYPES, logoProblem } from "../logo";

/** The file problem a refusal names (the bucket's or the action's size / type check), if any. */
function fileProblem(res: ActionResult<unknown> | undefined): "size" | "type" | "path" | null {
  if (!res || res.ok || res.code !== "VALIDATION_FAILED") return null;
  const errors = (res.detail as { errors?: { field: string; code: string }[] } | undefined)?.errors ?? [];
  if (errors.some((e) => e.field === "file" && e.code === "size")) return "size";
  if (errors.some((e) => e.field === "file")) return "type";
  if (errors.some((e) => e.field === "logo_path")) return "path";
  return null;
}

/**
 * «شعار الشركة» (T004 follow-ups Task 6): the logo printed at the top of the POS receipts (58 / 80 mm) and the POS A4 invoice, in grayscale.
 * PNG, JPEG or WebP up to 200 KB (no SVG). Each upload is a new object; «احذف الشعار» stops printing it. The till keeps its own copy for
 * offline printing and picks a change up at its next contact. The preview is a 5-minute signed link (the bucket is private).
 */
export function CompanyLogo({ companyId, stored }: { companyId: string; stored: { path: string; url: string | null } | null }) {
  const t = useTranslations("settings.company.logo");
  const ui = useUiMessages();
  const router = useRouter();
  const upload = useActionForm((form: FormData) => uploadCompanyLogoAction(companyId, form));
  const remove = useActionForm((id: string) => removeCompanyLogoAction(id));
  const [local, setLocal] = useState<"size" | "type" | null>(null);
  const [done, setDone] = useState<"uploaded" | "removed" | null>(null);
  const [confirming, setConfirming] = useState(false);
  const busy = upload.pending || remove.pending;
  const refused = fileProblem(upload.result);
  const problem = local ?? refused;

  async function onFile(file: File) {
    setDone(null);
    setConfirming(false);
    const p = logoProblem(file);
    setLocal(p);
    if (p) return;
    const form = new FormData();
    form.set("file", file);
    const res = await upload.submit(form);
    if (res?.ok) { setDone("uploaded"); router.refresh(); }
  }

  async function onRemove() {
    setDone(null);
    setLocal(null);
    const res = await remove.submit(companyId);
    setConfirming(false);
    if (res?.ok) { setDone("removed"); router.refresh(); }
  }

  return (
    <Card>
      <Stack>
        <Heading>{t("title")}</Heading>
        <Text>{t("intro")}</Text>
        {done ? <Alert tone="success">{t(done)}</Alert> : null}
        {problem ? <Alert tone="error">{t(`errors.${problem}`)}</Alert> : null}
        {!problem && upload.error ? <Alert tone="error">{upload.error}</Alert> : null}
        {remove.error ? <Alert tone="error">{remove.error}</Alert> : null}
        {stored ? (
          stored.url ? (
            // a private object behind a short-lived signed link: next/image cannot optimise it, and the preview must show the file as uploaded
            // eslint-disable-next-line @next/next/no-img-element
            <img src={stored.url} alt={t("alt")} width={160} data-testid="company-logo-preview" />
          ) : <Text variant="meta">{t("noPreview")}</Text>
        ) : <Text variant="meta" testId="company-logo-none">{t("none")}</Text>}
        <FileInput messages={ui.file} label={stored ? t("replace") : t("upload")} buttonLabel={t("choose")} accept={LOGO_TYPES.join(",")} loadingHint={t("loading")}
          disabled={busy} statusText={upload.pending ? t("uploading") : ""} statusTestId="company-logo-status" onFile={(f) => void onFile(f)} />
        <Text variant="meta">{t("hint")}</Text>
        {stored ? (
          confirming ? (
            <Alert tone="warning" action={
              <Actions>
                <Button variant="danger" pending={remove.pending} onClick={() => void onRemove()}>{t("removeConfirm")}</Button>
                <Button variant="ghost" disabled={remove.pending} onClick={() => setConfirming(false)}>{t("keep")}</Button>
              </Actions>
            }>{t("removeQuestion")}</Alert>
          ) : (
            <Actions><Button variant="ghost" disabled={busy} onClick={() => { setDone(null); setConfirming(true); }}>{t("remove")}</Button></Actions>
          )
        ) : null}
      </Stack>
    </Card>
  );
}
