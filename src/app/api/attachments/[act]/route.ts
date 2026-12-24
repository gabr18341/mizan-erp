import { attachmentAddSchema, attachmentRefSchema } from "@/features/attachments/schemas";
import { attachmentsService } from "@/features/attachments/service";
import { formRoute } from "@/lib/actions/form-route";
import { DOCUMENT_FILE_MAX_BYTES } from "@/lib/inventory/document-file";

// POST /api/attachments/add (form: companyId, docType, docId, fileId, name, file) | /remove {companyId, id} | /open {companyId, id} -> an ActionResult.
// Routes and not server actions: an upload that hangs must not hold back «try again», «view» or anything else of the page (post-form.ts).
// The bucket's policies, the table's and the two RPCs decide, with the member's session.
const userId = () => attachmentsService.currentUserId();
export async function POST(request: Request, { params }: { params: Promise<{ act: string }> }) {
  const { act } = await params;
  if (act === "add") return formRoute(request, { schema: attachmentAddSchema, maxBytes: DOCUMENT_FILE_MAX_BYTES + 100_000, userId, call: attachmentsService.add });
  if (act === "remove") return formRoute(request, { schema: attachmentRefSchema, maxBytes: 1_000, userId, call: (d) => attachmentsService.remove(d.companyId, d.id) });
  if (act === "open") return formRoute(request, { schema: attachmentRefSchema, maxBytes: 1_000, userId, call: (d) => attachmentsService.sign(d.companyId, d.id) });
  return new Response(null, { status: 404 });
}
