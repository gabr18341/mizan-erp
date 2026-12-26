import type { NextRequest } from "next/server";
import { getLocale, getTranslations } from "next-intl/server";
import { UNDELIVERED_EXPORT_CAP, UNDELIVERED_EXPORT_PAGE, undeliveredTable } from "@/features/inventory/export";
import { askUndelivered, inventoryService, stockService } from "@/features/inventory/service";
import { platformService } from "@/features/platform/service";
import { currentBranchId } from "@/lib/branch/current-branch";
import { csvFileName, csvResponse, csvText } from "@/lib/export/csv";
import { companyToday, exportGate, loose, refuseFields, refuseResult } from "@/lib/export/route";
import { canReadDeliveries } from "@/lib/nav/sections";
import type { UndeliveredRow } from "@/types/delivery";

// GET /api/inventory/deliveries/export?company=<id>&branch=&warehouse=&customer=&item=&days=
// The Excel (CSV) file of «مبيعات لم تُسلَّم» (T012): the page's right, filters and branch, read page after page up to UNDELIVERED_EXPORT_CAP lines.
// Quantities only: report_undelivered_sales gives no amount to anyone.
export async function GET(request: NextRequest) {
  const sp = request.nextUrl.searchParams;
  const companyId = sp.get("company") ?? "";
  const { shell, refusal } = await exportGate(companyId, {
    userId: () => inventoryService.currentUserId(),
    shell: (id) => platformService.shellData(id),
    allowed: (s) => canReadDeliveries(s.can),
  });
  if (refusal) return refusal;
  const asked = Object.fromEntries([...new Set(sp.keys())].map((k) => [k, sp.getAll(k)]));
  const ask = await askUndelivered(companyId, { ...asked, after: undefined }, currentBranchId(sp, shell.branches));
  if (Object.keys(ask.refused).length) return refuseFields(ask.refused);

  const rows: UndeliveredRow[] = [];
  let capped = false;
  for (let after: unknown = undefined; ;) {
    const page = await stockService.undelivered(companyId, { ...ask.filters, limit: UNDELIVERED_EXPORT_PAGE, after });
    if (!page.ok) return refuseResult(page);
    rows.push(...page.data.rows);
    if (!page.data.next) break;
    if (rows.length >= UNDELIVERED_EXPORT_CAP) { capped = true; break; }
    after = page.data.next;
  }
  const [locale, t, te] = await Promise.all([getLocale(), getTranslations("inventory.deliveries"), getTranslations("exports")]);
  const table = undeliveredTable(rows, { locale, t: loose(t) });
  return csvResponse(csvText(table.header, [...table.rows, ...(capped ? [[te("capped", { count: UNDELIVERED_EXPORT_CAP })]] : [])]), csvFileName("undelivered-sales", companyToday()));
}
