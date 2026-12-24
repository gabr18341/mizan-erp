import "server-only";
import { leaveIfClosed } from "@/lib/supabase/read-failed";
import { createServerClient } from "@/lib/supabase/server";
import { signFailure } from "@/features/sales/attachment";
import { fail, ok, toActionError } from "@/lib/actions/result";
import type { ActionResult, ErrorLike } from "@/lib/actions/result";
import { DOCUMENT_FILE_BUCKET } from "@/lib/inventory/document-file";
import type { DocumentFileType } from "@/lib/inventory/document-file";
import type { AttachmentDocType, DocumentAttachment } from "@/types/attachments";

function refused(what: string, error: ErrorLike, status?: number): ActionResult<never> {
  const mapped = toActionError({ ...error, status });
  if (mapped.code === "UNKNOWN") console.error("rpc failed", { what, code: error.code, status });
  return fail(mapped.code, mapped.detail);
}

export const attachmentsRepo = {
  async currentUserId(): Promise<string | null> {
    const db = await createServerClient();
    const { data, error } = await db.auth.getClaims();
    return error || !data?.claims.sub ? null : data.claims.sub;
  },

  /** A document's live attachments, the oldest first (RLS: who sees the document). null = they could not be read: the page says so and stands without them. */
  async list(companyId: string, docType: AttachmentDocType, docId: string): Promise<DocumentAttachment[] | null> {
    const db = await createServerClient();
    const { data, error } = await db.from("document_attachments").select("id,path,file_name,mime_type,size_bytes,created_at,created_by")
      .eq("company_id", companyId).eq("document_type", docType).eq("document_id", docId).is("removed_at", null).order("created_at").order("id");
    if (error) {
      leaveIfClosed(error);
      console.error("read failed", { what: "document attachments", code: error.code });
      return null;
    }
    if (data.length === 0) return [];
    const people = await db.from("company_members").select("user_id,invited_email").eq("company_id", companyId).in("user_id", [...new Set(data.map((a) => a.created_by))]);
    const name = new Map((people.data ?? []).map((m) => [m.user_id, m.invited_email]));
    return data.map((a) => ({ id: a.id, fileId: a.path.split("/").at(-1)!.split(".")[0], name: a.file_name, mime: a.mime_type, size: a.size_bytes, at: a.created_at, by: name.get(a.created_by) ?? null }));
  },

  /** The file into the bucket under its document (never replaced), as what its first bytes say: storage reads the type of the File itself (contentType is for raw bytes), and a phone may leave that empty. One that is there already is the same file sent again: the path holds its own id. */
  async upload(path: string, file: File, type: DocumentFileType): Promise<ActionResult<null>> {
    const db = await createServerClient();
    const { error } = await db.storage.from(DOCUMENT_FILE_BUCKET).upload(path, new File([file], "file", { type }), { upsert: false });
    if (!error) return ok(null);
    const e = error as { message?: string; status?: number | string; statusCode?: number | string };
    const status = String(e.statusCode ?? e.status ?? "");
    if (status === "409" || /already exists|duplicate/i.test(e.message ?? "")) return ok(null);
    if (status === "401" || status === "403" || /row-level security|unauthori[sz]ed|permission/i.test(e.message ?? "")) return fail("INSUFFICIENT_PERMISSION");
    if (status === "413" || /too large|exceeded the maximum/i.test(e.message ?? "")) return fail("VALIDATION_FAILED", { errors: [{ field: "file", code: "size" }] });
    if (status === "415" || /mime type/i.test(e.message ?? "")) return fail("VALIDATION_FAILED", { errors: [{ field: "file", code: "type" }] });
    console.error("upload failed", { what: "document attachment" });
    return fail("UNKNOWN");
  },

  /** document_attachment_add: the row that makes an uploaded file an attachment. */
  async add(i: { companyId: string; docType: AttachmentDocType; docId: string; path: string; name: string }): Promise<ActionResult<null>> {
    const db = await createServerClient();
    const { error, status } = await db.rpc("document_attachment_add", { p_company_id: i.companyId, p_document_type: i.docType, p_document_id: i.docId, p_path: i.path, p_file_name: i.name });
    return error ? refused("document_attachment_add", error, status) : ok(null);
  },

  /** document_attachment_remove: the row is closed, the file stays in the bucket. */
  async remove(companyId: string, id: string): Promise<ActionResult<null>> {
    const db = await createServerClient();
    const { error, status } = await db.rpc("document_attachment_remove", { p_company_id: companyId, p_attachment_id: id });
    return error ? refused("document_attachment_remove", error, status) : ok(null);
  },

  /** A five-minute link to one attachment, signed with the member's session: the bucket's policy opens a live attachment of a document he sees. */
  async sign(companyId: string, id: string): Promise<ActionResult<{ url: string }>> {
    const db = await createServerClient();
    const row = await db.from("document_attachments").select("path").eq("company_id", companyId).eq("id", id).is("removed_at", null).maybeSingle();
    if (row.error) {
      console.error("read failed", { what: "document attachment", code: row.error.code });
      return fail("UNKNOWN");
    }
    if (!row.data) return fail("NOT_FOUND");
    const { data, error } = await db.storage.from(DOCUMENT_FILE_BUCKET).createSignedUrl(row.data.path, 300);
    if (!error && data?.signedUrl) return ok({ url: data.signedUrl });
    const why = error ? signFailure(error as { message?: string; status?: number | string; statusCode?: number | string }) : "failed";
    if (why === "failed") console.error("sign failed", { what: "document attachment" });
    return fail(why === "not_found" ? "NOT_FOUND" : "UNKNOWN");
  },
};
export type AttachmentsRepo = typeof attachmentsRepo;
