import type { NextRequest } from "next/server";
import { getLocale, getTranslations } from "next-intl/server";
import { platformService } from "@/features/platform/service";
import { apAgingTable, IMPORT_EXPENSES_EXPORT_CAP, importCostsTable, importExpensesTable, isPurchasesExport, PURCHASE_INVOICES_EXPORT_CAP, purchaseInvoicesTable, SUPPLIERS_EXPORT_CAP, supplierStatementTable, suppliersTable } from "@/features/purchases/export";
import type { ExportTable } from "@/features/purchases/export";
import { partiesService } from "@/features/parties/service";
import { supplierFilters } from "@/features/purchases/supplier-filter";
import { purchasesService } from "@/features/purchases/service";
import { countryName } from "@/lib/text/countries";
import { currentBranchId } from "@/lib/branch/current-branch";
import { csvFileName, csvResponse, csvText } from "@/lib/export/csv";
import { companyToday, dayParam, exportGate, loose, refuse, refuseFields, refuseResult, UUID } from "@/lib/export/route";
import { hasPurchases, readsUnallocated } from "@/lib/nav/sections";
import { IMPORT_GROUPS, IMPORT_STATES } from "@/types/import-costs";

// GET /api/purchases/export/<kind>?company=<id>&…
//   ap-aging            ?kind=&country=&category=&branch=      (the «علينا للموردين» page)
//   supplier-statement  ?supplier=<id>&from=&to=               (a supplier's statement page)
//   suppliers           ?q=&status=&kind=&country=&category=   (the suppliers list: a purchases right, no cost view needed, as the page)
//   invoices            ?tab=drafts|unreceived&branch=         (the purchase invoices list: purchases.invoice.post or purchases.order.create)
//   import-costs        ?invoice=<id>                          (the cost sheet of a shipment: as its page, purchases.invoice.post or purchases.order.create)
//   import-expenses     ?from=&to=&state=&by=&branch=          (the tab «الاستيراد» of the reports: the cost view, and posting purchases or closing periods, whatever his purchases right)
// The same gate as the pages (purchaseShell): a purchases right and inventory.cost.view (every purchase figure is cost), the aging also
// purchases.payment.post or suppliers.manage; the suppliers list needs a purchases right only (no figure of it is cost). The RPC authorizes again and scopes the branches under the member's session.
export async function GET(request: NextRequest, ctx: RouteContext<"/api/purchases/export/[kind]">) {
  const { kind } = await ctx.params;
  const sp = request.nextUrl.searchParams;
  const companyId = sp.get("company") ?? "";
  if (!isPurchasesExport(kind)) return refuse(400, "VALIDATION_FAILED");
  const { shell, refusal } = await exportGate(companyId, {
    userId: () => purchasesService.currentUserId(),
    shell: (id) => platformService.shellData(id),
    allowed: (s) => kind === "import-expenses" ? readsUnallocated(s.can) : hasPurchases(s.can) && (kind === "suppliers" || !!s.can.costView) && (kind === "ap-aging" ? !!(s.can.purchasePayment || s.can.suppliersManage) : kind === "invoices" || kind === "import-costs" ? !!(s.can.purchaseInvoice || s.can.purchaseOrder) : true),
  });
  if (refusal) return refusal;

  const of = Object.fromEntries(Object.entries(supplierFilters((k) => sp.get(k) ?? undefined)).filter(([, v]) => v)); // only those set
  const errors: Record<string, string> = {};
  let table: ExportTable;
  let name: string;
  const tail: string[] = [];

  if (kind === "ap-aging") {
    const branch = currentBranchId(sp, shell.branches);
    const res = await purchasesService.apAgingResult(companyId, { branchIds: branch ? [branch] : undefined, ...of });
    if (!res.ok) return refuseResult(res);
    const tp = await getTranslations("purchases.payables");
    table = apAgingTable(res.data, { payables: loose(tp), reports: loose(await getTranslations("purchases.reports")), exports: loose(await getTranslations("exports")) });
    if (res.data.truncated) tail.push(tp("truncated"));
    name = "purchases-ap-aging";
  } else if (kind === "suppliers") {
    const status = sp.get("status") || "active";
    if (status !== "active" && status !== "inactive" && status !== "all") return refuseFields({ status: "invalid" });
    // as the page: no balance column (that one is cost, read only with the cost view), never the bank data
    const list = await purchasesService.suppliersAll(companyId, { q: (sp.get("q") ?? "").slice(0, 100), status: status as "active" | "inactive" | "all", ...of });
    const [locale, categories] = await Promise.all([getLocale(), partiesService.categories(companyId, "supplier")]);
    const names = new Map(categories.map((g) => [g.id, locale === "en" && g.nameEn ? g.nameEn : g.nameAr]));
    table = suppliersTable(list.rows, { suppliers: loose(await getTranslations("purchases.suppliers")) }, { category: (id) => names.get(id) ?? null, country: (code) => countryName(code, locale) });
    if (list.cut) tail.push((await getTranslations("exports"))("capped", { count: SUPPLIERS_EXPORT_CAP }));
    name = "purchases-suppliers";
  } else if (kind === "invoices") {
    const drafts = sp.get("tab") === "drafts", unreceived = sp.get("tab") === "unreceived";
    const list = await purchasesService.invoicesAll(companyId, { branchId: currentBranchId(sp, shell.branches), ...(drafts ? { status: "draft" as const } : {}), ...(unreceived ? { unreceived } : {}) });
    const te = await getTranslations("exports");
    table = purchaseInvoicesTable(list.rows, { receipt: loose(await getTranslations("purchases.receipt.state")), invoices: loose(await getTranslations("purchases.invoices")), status: loose(await getTranslations("purchases.status")), exports: loose(te) }, companyToday());
    if (list.cut) tail.push(te("capped", { count: PURCHASE_INVOICES_EXPORT_CAP }));
    name = drafts ? "purchases-drafts" : unreceived ? "purchases-unreceived" : "purchases-invoices";
  } else if (kind === "import-costs") {
    const invoiceId = sp.get("invoice") ?? "";
    if (!UUID.test(invoiceId)) return refuseFields({ invoice: "invalid" });
    const res = await purchasesService.importCosts(companyId, invoiceId);
    if (!res.ok) return refuseResult(res);
    table = importCostsTable(res.data, loose(await getTranslations("inventoryCost.shipment")), (await getLocale()) === "en");
    name = "import-costs";
  } else if (kind === "import-expenses") {
    const from = dayParam(sp, "from", errors), to = dayParam(sp, "to", errors);
    const state = IMPORT_STATES.find((x) => x === (sp.get("state") || "all")), by = IMPORT_GROUPS.find((x) => x === (sp.get("by") || "kind")), branch = currentBranchId(sp, shell.branches);
    if (!state) errors.state = "invalid";
    if (!by) errors.by = "invalid";
    if (!state || !by || Object.keys(errors).length) return refuseFields(errors);
    const res = await purchasesService.importExpensesAll(companyId, { from, to, branchIds: branch ? [branch] : undefined, state, groupBy: by });
    if (!res.ok) return refuseResult(res);
    table = importExpensesTable(res.data, by, loose(await getTranslations("inventoryCost.imports")), (await getLocale()) === "en");
    if (res.data.cut) tail.push((await getTranslations("exports"))("capped", { count: IMPORT_EXPENSES_EXPORT_CAP }));
    name = "import-expenses";
  } else {
    const supplierId = sp.get("supplier") ?? "";
    if (!UUID.test(supplierId)) errors.supplier = "invalid";
    const from = dayParam(sp, "from", errors);
    const to = dayParam(sp, "to", errors);
    if (Object.keys(errors).length) return refuseFields(errors);
    const [supplier, res] = await Promise.all([purchasesService.supplier(companyId, supplierId), purchasesService.statement(companyId, supplierId, from ?? null, to ?? null)]);
    if (!supplier) return refuse(404, "NOT_FOUND");
    if (!res.ok) return refuseResult(res);
    const ts = await getTranslations("purchases.statement");
    table = supplierStatementTable(res.data, { statement: loose(ts) });
    if (res.data.branch_scoped) tail.push(ts("branchScoped"));
    if (res.data.truncated) tail.push(ts("truncated"));
    name = "purchases-supplier-statement";
  }
  return csvResponse(csvText(table.header, [...table.rows, ...tail.map((m) => [m])]), csvFileName(name, companyToday()));
}
