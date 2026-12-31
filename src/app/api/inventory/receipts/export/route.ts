import type { NextRequest } from "next/server";
import { getLocale, getTranslations } from "next-intl/server";
import { UNRECEIVED_EXPORT_CAP, UNRECEIVED_EXPORT_PAGE, unreceivedTable } from "@/features/inventory/export";
import { askUnreceived, inventoryService, stockService } from "@/features/inventory/service";
import { platformService } from "@/features/platform/service";
import { currentBranchId } from "@/lib/branch/current-branch";
import { csvFileName, csvResponse, csvText } from "@/lib/export/csv";
import { companyToday, exportGate, loose, refuseFields, refuseResult } from "@/lib/export/route";
import { canReadGoodsReceipts } from "@/lib/nav/sections";
import type { UnreceivedRow } from "@/types/receipt";

// GET /api/inventory/receipts/export?company=<id>&branch=&warehouse=&supplier=&item=&days=
// The Excel (CSV) file of «مشتريات لم تُستلم» (T013): the page's right, filters and branch, read page after page up to UNRECEIVED_EXPORT_CAP lines.
// Quantities only: the value the RPC answers to who sees costs is not in the file.
export async function GET(request: NextRequest) {
  const sp = request.nextUrl.searchParams;
  const companyId = sp.get("company") ?? "";
  const { shell, refusal } = await exportGate(companyId, {
    userId: () => inventoryService.currentUserId(),
    shell: (id) => platformService.shellData(id),
    allowed: (s) => canReadGoodsReceipts(s.can),
  });
  if (refusal) return refusal;
  const asked = Object.fromEntries([...new Set(sp.keys())].map((k) => [k, sp.getAll(k)]));
  const ask = await askUnreceived(companyId, { ...asked, after: undefined }, currentBranchId(sp, shell.branches));
  if (Object.keys(ask.refused).length) return refuseFields(ask.refused);

  const rows: UnreceivedRow[] = [];
  let capped = false;
  for (let after: unknown = undefined; ;) {
    const page = await stockService.unreceived(companyId, { ...ask.filters, limit: UNRECEIVED_EXPORT_PAGE, after });
    if (!page.ok) return refuseResult(page);
    rows.push(...page.data.rows);
    if (!page.data.next) break;
    if (rows.length >= UNRECEIVED_EXPORT_CAP) { capped = true; break; }
    after = page.data.next;
  }
  const [locale, t, te] = await Promise.all([getLocale(), getTranslations("inventory.receipts"), getTranslations("exports")]);
  const table = unreceivedTable(rows, { locale, t: loose(t) });
  return csvResponse(csvText(table.header, [...table.rows, ...(capped ? [[te("capped", { count: UNRECEIVED_EXPORT_CAP })]] : [])]), csvFileName("unreceived-purchases", companyToday()));
}
