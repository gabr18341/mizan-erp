import "server-only";
import { fail } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import { DOCUMENT_FILE_MAX_BYTES, documentFileExtension, documentFileName, sniffDocumentFile } from "@/lib/inventory/document-file";
import { attachmentsRepo } from "./repository";
import type { AttachmentsRepo } from "./repository";
import type { AttachmentAddInput } from "./schemas";

export function makeAttachmentsService(repo: AttachmentsRepo) {
  return {
    currentUserId: repo.currentUserId,
    list: repo.list,
    remove: repo.remove,
    sign: repo.sign,
    /**
     * The file first, then its row. What the file is comes from its own first bytes, never from its name. A row that fails leaves a file no row names, which
     * nobody can open; the next press of the same file finds it there and writes the row (the path holds the file's own id). Never a row without a file:
     * the RPC looks for it.
     */
    async add(i: AttachmentAddInput): Promise<ActionResult<null>> {
      const type = sniffDocumentFile(new Uint8Array(await i.file.slice(0, 16).arrayBuffer()));
      if (!type) return fail("VALIDATION_FAILED", { errors: [{ field: "file", code: "type" }] });
      if (i.file.size > DOCUMENT_FILE_MAX_BYTES) return fail("VALIDATION_FAILED", { errors: [{ field: "file", code: "size" }] });
      const path = `${i.companyId}/${i.docType}/${i.docId}/${i.fileId}.${documentFileExtension(type)}`;
      const stored = await repo.upload(path, i.file, type);
      if (!stored.ok) return stored;
      return repo.add({ companyId: i.companyId, docType: i.docType, docId: i.docId, path, name: documentFileName(i.name, type) });
    },
  };
}
export const attachmentsService = makeAttachmentsService(attachmentsRepo);
