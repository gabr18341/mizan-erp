import { postForm } from "@/lib/actions/post-form";
import type { AttachmentDocType, DocumentAttachment } from "@/types/attachments";

// What the panel sends (/api/attachments/[act]). Each may be sent again after a lost answer: the same file id is the same row, a removed one stays removed.
/** up to 2 MB on the slowest line that works at all */
const FILE_MS = 180_000;
const SHORT_MS = 60_000;
const LIST_MS = 20_000;

export function sendAttachment(i: { companyId: string; docType: AttachmentDocType; docId: string; fileId: string; name: string; file: Blob }) {
  const form = new FormData();
  for (const [k, v] of Object.entries({ companyId: i.companyId, docType: i.docType, docId: i.docId, fileId: i.fileId, name: i.name })) form.set(k, v);
  form.set("file", i.file, "file");
  return postForm<unknown>("/api/attachments/add", form, FILE_MS);
}
export const removeAttachment = (ref: { companyId: string; id: string }) => postForm<unknown>("/api/attachments/remove", ref, SHORT_MS);
export const attachmentLink = (ref: { companyId: string; id: string }) => postForm<{ url: string }>("/api/attachments/open", ref, SHORT_MS);
/** The files as they are now. After a lost answer the page itself is not read again: on a dead line Next would leave it for the browser's «no internet». */
export const attachmentList = (of: { companyId: string; docType: AttachmentDocType; docId: string }) => postForm<DocumentAttachment[]>("/api/attachments/list", of, LIST_MS);
