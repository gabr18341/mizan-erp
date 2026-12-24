"use client";

import { useTranslations } from "next-intl";
import { Alert } from "@/components/ui/Alert";
import { Card } from "@/components/ui/Card";
import { NoPrint, Stack } from "@/components/ui/layout";
import { lazyRetry } from "@/components/ui/lazy-retry";
import { Heading, Text } from "@/components/ui/text";
import type { AttachmentDocType, DocumentAttachment } from "@/types/attachments";

const AttachmentsPanel = lazyRetry(() => import("./AttachmentsPanel").then((m) => m.AttachmentsPanel));

/**
 * The files of one document (T009), the same part on the sales invoice, the quote and the purchase invoice: its list, a preview, and adding and removing for
 * who may. Nothing at all (and nothing fetched) for a reader of a document that has none. Never on paper, never on a share link.
 */
export function DocumentAttachments({ companyId, docType, docId, files, canAdd, canRemove }: {
  companyId: string; docType: AttachmentDocType; docId: string;
  /** null = they could not be read now */
  files: DocumentAttachment[] | null; canAdd: boolean; canRemove: boolean;
}) {
  const t = useTranslations("attachments");
  if (files?.length === 0 && !canAdd) return null;
  return (
    <NoPrint>
      <Card>
        <Stack>
          <Heading>{t("title")}</Heading>
          {files === null ? <Alert tone="warning">{t("loadFailed")}</Alert> : (
            <AttachmentsPanel companyId={companyId} docType={docType} docId={docId} files={files} canAdd={canAdd} canRemove={canRemove}
              fallback={files.length > 0 ? <Text variant="meta">{files.map((f) => f.name).join("، ")}</Text> : null} />
          )}
        </Stack>
      </Card>
    </NoPrint>
  );
}
