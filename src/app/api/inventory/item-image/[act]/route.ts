import { itemImageRemoveSchema, itemImageSchema } from "@/features/inventory/schemas";
import { inventoryService } from "@/features/inventory/service";
import { formRoute } from "@/lib/actions/form-route";
import { ITEM_IMAGE_MAX_BYTES, ITEM_THUMB_MAX_BYTES } from "@/lib/inventory/item-image";

// POST /api/inventory/item-image/set (form: companyId, itemId, image, thumb; both already made small on the device) | /remove {companyId, itemId} -> an ActionResult.
// Routes and not server actions: a picture that hangs must not hold back «try again» or anything else of the page (post-form.ts).
const userId = () => inventoryService.currentUserId();
export async function POST(request: Request, { params }: { params: Promise<{ act: string }> }) {
  const { act } = await params;
  if (act === "set") return formRoute(request, { schema: itemImageSchema, maxBytes: ITEM_IMAGE_MAX_BYTES + ITEM_THUMB_MAX_BYTES + 100_000, userId, call: inventoryService.setItemImage });
  if (act === "remove") return formRoute(request, { schema: itemImageRemoveSchema, maxBytes: 1_000, userId, call: inventoryService.removeItemImage });
  return new Response(null, { status: 404 });
}
