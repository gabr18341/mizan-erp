import type { NextRequest } from "next/server";
import { getLocale, getTranslations } from "next-intl/server";
import { z } from "zod";
import { ITEMS_EXPORT_CAP, ITEMS_EXPORT_PAGE, itemsTable } from "@/features/inventory/export";
import { inventoryService } from "@/features/inventory/service";
import { platformService } from "@/features/platform/service";
import { currentBranchId } from "@/lib/branch/current-branch";
import { csvFileName, csvResponse, csvText } from "@/lib/export/csv";
import { companyToday, exportGate, loose, refuseFields } from "@/lib/export/route";
import type { ItemCursor, ItemFilters, ItemListRow } from "@/types/inventory";

// GET /api/inventory/items/export?company=<id>&category=&kind=&status=&brand=&branch=
// The Excel (CSV) export of the items list: the page's filters (category with its sub-categories, kind, status, brand) and its branch, read through
// the same itemsPage call (the quantities on hand of the shell's branch, the default list's price), page after page up to
// ITEMS_EXPORT_CAP rows. Average and last cost only for a member holding inventory.cost.view. A file that hits the cap says so on its last line.
const KINDS = ["stock", "service"] as const;

export async function GET(request: NextRequest) {
  const sp = request.nextUrl.searchParams;
  const companyId = sp.get("company") ?? "";
  const { shell, refusal } = await exportGate(companyId, {
    userId: () => inventoryService.currentUserId(),
    shell: (id) => platformService.shellData(id),
    allowed: (s) => !!s.can.inventory,
  });
  if (refusal) return refusal;

  // a filter that is present must be a valid one: a hand-edited address is refused, never exported as another list
  const errors: Record<string, string> = {};
  const category = sp.get("category") || undefined;
  if (category && !z.uuid().safeParse(category).success) errors.category = "invalid";
  const kind = sp.get("kind") || undefined;
  if (kind && !(KINDS as readonly string[]).includes(kind)) errors.kind = "invalid";
  const status = sp.get("status") || "active";
  if (status !== "active" && status !== "inactive" && status !== "all") errors.status = "invalid";
  const brand = sp.get("brand")?.trim() || undefined;
  if (brand && brand.length > 100) errors.brand = "invalid";
  if (Object.keys(errors).length) return refuseFields(errors);
  const filters: ItemFilters = { brand, categoryId: category, kind: kind as ItemFilters["kind"], status: status as NonNullable<ItemFilters["status"]> };

  const costView = shell.can.costView;
  const branchId = currentBranchId(sp, shell.branches);
  const [locale, categories, units, lists, suppliers] = await Promise.all([
    getLocale(), inventoryService.listCategories(companyId), inventoryService.listUnits(companyId), inventoryService.listPriceLists(companyId),
    inventoryService.listSupplierOptions(companyId),
  ]);
  // a category must be one the page would offer
  if (category && !categories.some((c) => c.id === category)) return refuseFields({ category: "not_found" });
  const defaultListId = lists.find((l) => l.isDefault)?.id ?? null;

  const rows: ItemListRow[] = [];
  let capped = false;
  let after: ItemCursor | null = null;
  for (;;) {
    const page = await inventoryService.itemsPage(companyId, filters, after, { costVisible: costView, defaultListId, branchId, pageSize: ITEMS_EXPORT_PAGE, more: true });
    rows.push(...page.rows);
    if (!page.next) break;
    if (rows.length >= ITEMS_EXPORT_CAP) { capped = true; break; }
    after = page.next;
  }

  const [ti, tc, te] = await Promise.all([getTranslations("inventory.items"), getTranslations("inventoryCost"), getTranslations("exports")]);
  const table = itemsTable(rows, { locale, categories, units, suppliers, costView, words: { items: loose(ti), cost: loose(tc), exports: loose(te) } });
  const tail = capped ? [[te("capped", { count: ITEMS_EXPORT_CAP })]] : [];
  return csvResponse(csvText(table.header, [...table.rows, ...tail]), csvFileName("inventory-items", companyToday()));
}
