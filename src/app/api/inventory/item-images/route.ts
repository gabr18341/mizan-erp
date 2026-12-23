import type { NextRequest } from "next/server";
import { z } from "zod";
import { inventoryService } from "@/features/inventory/service";
import { ITEM_LINKS_MAX, isItemImagePath } from "@/lib/inventory/item-image";

// POST /api/inventory/item-images {company, paths} -> {ok, data: {<path>: <link good for an hour>}}
// The lists and pickers ask for the links of the pictures on screen together (components/item-image-links.ts), after their rows are shown: no read of a
// list or a search signs anything. The links are made with the member's session: the bucket's policy decides, a path without a link shows the placeholder.
const PRIVATE = { "Cache-Control": "private, no-store" };
const body = z.object({ company: z.uuid(), paths: z.array(z.string().max(200)).min(1).max(ITEM_LINKS_MAX) });

export async function POST(request: NextRequest) {
  const parsed = body.safeParse(await request.json().catch(() => null));
  if (!parsed.success || !parsed.data.paths.every((p) => isItemImagePath(parsed.data.company, p))) return Response.json({ ok: false, code: "VALIDATION_FAILED" }, { status: 400, headers: PRIVATE });
  if (!(await inventoryService.currentUserId())) return Response.json({ ok: false, code: "NOT_AUTHENTICATED" }, { status: 401, headers: PRIVATE });
  return Response.json({ ok: true, data: await inventoryService.itemImageLinks(parsed.data.paths), warnings: [] }, { headers: PRIVATE });
}
