import type { NextRequest } from "next/server";
import { getTranslations } from "next-intl/server";
import { inventoryService, reportService, stockService } from "@/features/inventory/service";
import { platformService } from "@/features/platform/service";
import { csvResponse } from "@/lib/export/csv";
import { currentBranchId } from "@/lib/branch/current-branch";
import { REPORT_DEFS, changeWord, checkChoices, csvFileName, isInventoryReport, queryFromSearch, toCsv, toTable } from "@/lib/inventory/reports";
import type { CsvWords } from "@/lib/inventory/reports";

// GET /api/inventory/reports/<report>?company=<id>&branch=…&<the report's filters>&format=csv
// The Excel (CSV) export of an inventory report page: the same filters, the same permission checks (the RPC authorizes and scopes the
// branches; the valuation is not read for a member without inventory.cost.view, and the mixed reports carry cost columns only for a
// member who holds it AND when the RPC returned them). Server-generated: a UTF-8 BOM, formula-safe cells, an ASCII file name.
const PRIVATE = { "Cache-Control": "private, no-store" };
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const COMPANY_TZ = "Africa/Khartoum";

const reasonKey = (r: string) => (r === "expired" ? "expiredReason" : r);

export async function GET(request: NextRequest, ctx: RouteContext<"/api/inventory/reports/[report]">) {
  const { report } = await ctx.params;
  const sp = request.nextUrl.searchParams;
  const companyId = sp.get("company") ?? "";
  if (!isInventoryReport(report) || !UUID.test(companyId) || sp.get("format") !== "csv") {
    return Response.json({ ok: false, code: "VALIDATION_FAILED" }, { status: 400, headers: PRIVATE });
  }
  if (!(await inventoryService.currentUserId())) return Response.json({ ok: false, code: "NOT_AUTHENTICATED" }, { status: 401, headers: PRIVATE });
  const shell = await platformService.shellData(companyId);
  if (!shell || !shell.can.inventory) return Response.json({ ok: false, code: "NOT_A_MEMBER" }, { status: 403, headers: PRIVATE });
  const { query, errors: formErrors } = queryFromSearch(report, sp);
  const refuse = (errors: Record<string, string>) =>
    Response.json({ ok: false, code: "VALIDATION_FAILED", detail: { errors: Object.entries(errors).map(([field, code]) => ({ field, code })) } }, { status: 400, headers: PRIVATE });
  if (Object.keys(formErrors).length) return refuse(formErrors);
  const costView = shell.can.costView;
  const branchId = currentBranchId(sp, shell.branches);
  // as the page (I2): a warehouse or category id must be one the page would offer; a refused one is never sent to the RPC
  const def = REPORT_DEFS[report];
  const listed = !(def.cost === "only" && !costView);
  const [warehouses, categories] = await Promise.all([
    query.warehouseId && def.filters.includes("warehouse") && listed ? stockService.warehousesWithInactive(companyId) : Promise.resolve(null),
    query.categoryId && def.filters.includes("category") && listed ? inventoryService.listCategories(companyId) : Promise.resolve(null),
  ]);
  const choiceErrors = checkChoices(query, { warehouses, categories, branchId });
  if (Object.keys(choiceErrors).length) return refuse(choiceErrors);
  const res = await reportService.csv(report, companyId, query, { branchId, costView });
  if (res.status === "restricted") return Response.json({ ok: false, code: "INSUFFICIENT_PERMISSION", detail: { code: "cost_restricted" } }, { status: 403, headers: PRIVATE });
  if (res.status === "needItem") return Response.json({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "item_id", code: "required" }] } }, { status: 400, headers: PRIVATE });
  if (res.status === "itemNotFound") return Response.json({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "item_id", code: "not_found" }] } }, { status: 400, headers: PRIVATE });
  if (res.status === "error") {
    const r = res.result;
    const code = r.ok ? "UNKNOWN" : r.code;
    const status = code === "INSUFFICIENT_PERMISSION" || code === "NOT_A_MEMBER" ? 403 : code === "RATE_LIMITED" ? 429 : 400;
    return Response.json(r, { status, headers: PRIVATE });
  }

  const t = await getTranslations("inventoryReports");
  const changes = res.view.kind === "item-card" && res.view.changes.length > 0 ? await getTranslations("inventoryCost.reports") : null;
  const words: CsvWords = {
    moveType: (m) => (t.has(`moveTypes.${m}`) ? t(`moveTypes.${m}`) : m),
    status: (s) => t(`values.${s}`), reason: (r) => t(`values.${reasonKey(r)}`), level: (l) => t(l === "item" ? "values.levelItem" : "values.levelWarehouse"),
    kind: (k) => (["opening", "in", "out", "closing", "gains", "losses", "net", "allTransfers", "byReason"].includes(k) ? t(`totals.${k === "gains" ? "gainsShort" : k === "losses" ? "lossesShort" : k}`) : t(`values.${k}`)),
    neverSold: t("values.neverSold"),
    change: (c) => (changes ? changes(`change.${changeWord(c)}`, { number: c.number ?? "" }).trim() : ""),
    count: (key, n) => t(`totals.${key}`, { count: n }),
  };
  const dayOf = (ts: string) => (ts ? new Intl.DateTimeFormat("en-GB", { timeZone: COMPANY_TZ, day: "2-digit", month: "2-digit", year: "numeric" }).format(new Date(ts)) : "");
  const table = toTable(res.view, words, dayOf);
  // cost words are read only when the export carries cost columns (a cost-view member's valuation or a mixed report with cost)
  const tc = table.columns.some((c) => c.cost) ? await getTranslations("inventoryCost.reports") : null;
  const header = table.columns.map((c) => (c.cost ? (tc ? tc(c.key) : "") : t(`columns.${c.key}`)));
  const rows = [...table.rows, ...table.totals];
  if (res.capped) rows.push([t("states.csvCapped")]);
  if (table.under && changes) rows.push([], table.under.columns.map((c) => changes(c.key)), ...table.under.rows); // T013 PR 5b: after the moves, an empty line, then the changes of cost
  const today = new Intl.DateTimeFormat("en-CA", { timeZone: COMPANY_TZ }).format(new Date());
  return csvResponse(toCsv(header, rows), csvFileName(report, today));
}
