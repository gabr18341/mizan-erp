import type { NextRequest } from "next/server";
import { getLocale, getTranslations } from "next-intl/server";
import { SLIPS_EXPORT_CAP, SLIPS_EXPORT_PAGE, SLIPS_EXPORT_TILL_PAGE, slipsTable } from "@/features/inventory/export";
import { askSlips, inventoryService, stockService } from "@/features/inventory/service";
import { platformService } from "@/features/platform/service";
import { currentBranchId } from "@/lib/branch/current-branch";
import { csvFileName, csvResponse, csvText } from "@/lib/export/csv";
import { companyToday, exportGate, loose, refuseFields, refuseResult } from "@/lib/export/route";
import type { SlipRow } from "@/types/slip";

// GET /api/inventory/slips/export?company=<id>&branch=&source=&number=&direction=&warehouse=&item=&user=&from=&to=
// The Excel (CSV) file of the stock slips list (T011): the page's filters and branch, checked by the same askSlips and read through the same
// stockService.slips, page after page up to SLIPS_EXPORT_CAP rows (the page's own place in the list is ignored: the file starts at the newest).
// The value column exists only when report_stock_slips says the caller sees cost (inventory.cost.view); a cut file says so on its last line.
export async function GET(request: NextRequest) {
  const sp = request.nextUrl.searchParams;
  const companyId = sp.get("company") ?? "";
  const { shell, refusal } = await exportGate(companyId, {
    userId: () => inventoryService.currentUserId(),
    shell: (id) => platformService.shellData(id),
    allowed: (s) => !!s.can.inventory,
  });
  if (refusal) return refusal;
  const branchId = currentBranchId(sp, shell.branches);
  // every value of a filter, as a page gets them: written twice, the first one counts here as it does there
  const asked = Object.fromEntries([...new Set(sp.keys())].map((k) => [k, sp.getAll(k)]));
  const ask = await askSlips(companyId, { ...asked, after: undefined }, branchId);
  if (Object.keys(ask.refused).length) return refuseFields(ask.refused);

  const limit = ask.filters.source === "pos" ? SLIPS_EXPORT_TILL_PAGE : SLIPS_EXPORT_PAGE;
  const rows: SlipRow[] = [];
  let cost = true;
  let numberCut = false;
  let capped = false;
  for (let after: unknown = undefined; ;) {
    const page = await stockService.slips(companyId, { ...ask.filters, limit, after });
    if (!page.ok) return refuseResult(page);
    rows.push(...page.data.rows);
    cost = cost && page.data.costVisible;
    numberCut = numberCut || page.data.numberCut;
    if (!page.data.next) break;
    if (rows.length >= SLIPS_EXPORT_CAP) { capped = true; break; }
    after = page.data.next;
  }
  const [locale, people, t, roles, te, tc] = await Promise.all([getLocale(), stockService.people(companyId), getTranslations("inventory.slips"), getTranslations("roles"),
    getTranslations("exports"), cost ? getTranslations("inventoryCost.reports") : Promise.resolve(null)]);
  const table = slipsTable(rows, { locale, people, cost, words: { slips: loose(t), cost: tc ? loose(tc) : null, roles: loose(roles) } });
  const tail = [...(capped ? [[te("capped", { count: SLIPS_EXPORT_CAP })]] : []), ...(numberCut ? [[t("numberCut")]] : [])];
  return csvResponse(csvText(table.header, [...table.rows, ...tail]), csvFileName("stock-slips", companyToday()));
}
