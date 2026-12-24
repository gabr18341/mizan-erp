import { z } from "zod";
import { ATTACHMENT_DOC_TYPES } from "@/types/attachments";

// Light validation of the attachments' actions; the bucket, its policies and the two RPCs are the authority (TRD 08 §2).
export const attachmentAddSchema = z.object({
  companyId: z.uuid(),
  docType: z.enum(ATTACHMENT_DOC_TYPES),
  docId: z.uuid(),
  /** made once per chosen file: sending it again after a lost answer finds the same file and the same row */
  fileId: z.uuid(),
  name: z.string().max(300),
  file: z.instanceof(File),
});
export type AttachmentAddInput = z.infer<typeof attachmentAddSchema>;
export const attachmentListSchema = attachmentAddSchema.pick({ companyId: true, docType: true, docId: true });
export const attachmentRefSchema = z.object({ companyId: z.uuid(), id: z.uuid() });
