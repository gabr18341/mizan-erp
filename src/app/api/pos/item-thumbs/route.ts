import type { NextRequest } from "next/server";
import { z } from "zod";
import { inventoryService } from "@/features/inventory/service";
import { isItemImagePath, ITEM_THUMBS_PER_REQUEST } from "@/lib/inventory/item-image";

// POST /api/pos/item-thumbs {company, paths} -> {ok, data: [{path, base64} | {path, failed: true}]}
// The till's small item pictures (src/pos/item-thumbs.ts), a few per request, downloaded with the member's session: the bucket's policy decides, and a path
// that is not there is left out, one that could not be read this time is named as failed, so the till asks for it again. A route and not a server action: the browser sends server actions one after another, so a picture would hold back a sale's
// upload. Not cached anywhere on the way: the device keeps its own copy.
const PRIVATE = { "Cache-Control": "private, no-store" };
const body = z.object({ company: z.uuid(), paths: z.array(z.string().max(200)).min(1).max(ITEM_THUMBS_PER_REQUEST) });

export async function POST(request: NextRequest) {
  const parsed = body.safeParse(await request.json().catch(() => null));
  if (!parsed.success || !parsed.data.paths.every((p) => isItemImagePath(parsed.data.company, p))) return Response.json({ ok: false, code: "VALIDATION_FAILED" }, { status: 400, headers: PRIVATE });
  if (!(await inventoryService.currentUserId())) return Response.json({ ok: false, code: "NOT_AUTHENTICATED" }, { status: 401, headers: PRIVATE });
  return Response.json({ ok: true, data: await inventoryService.itemThumbs(parsed.data.paths), warnings: [] }, { headers: PRIVATE });
}
