import type { NextRequest } from "next/server";
import { getLocale, getTranslations } from "next-intl/server";
import { z } from "zod";
import { filtersFromSearch } from "@/features/accounting/schemas";
import { accountingService, reportTable, toCsv } from "@/features/accounting/service";
import { isReportKind } from "@/types/accounting";

// GET /api/accounting/reports/<kind>?company=<id>&from=…&to=…&branch=…&by_branch=1&format=csv|json
// Interactive reads and the Excel (CSV) export of the report pages. The report RPC authorizes (reports.profit.view) and
// scopes the branches to the caller; this handler only validates the query and shapes the response.
const PRIVATE = { "Cache-Control": "private, no-store" };

export async function GET(request: NextRequest, ctx: RouteContext<"/api/accounting/reports/[report]">) {
  const { report } = await ctx.params;
  const sp = request.nextUrl.searchParams;
  const companyId = sp.get("company") ?? "";
  if (!isReportKind(report) || !z.uuid().safeParse(companyId).success) {
    return Response.json({ ok: false, code: "VALIDATION_FAILED" }, { status: 400, headers: PRIVATE });
  }
  if (!(await accountingService.currentUserId())) {
    return Response.json({ ok: false, code: "NOT_AUTHENTICATED" }, { status: 401, headers: PRIVATE });
  }
  const res = await accountingService.report(report, companyId, filtersFromSearch(sp));
  if (!res.ok) {
    const status = res.code === "INSUFFICIENT_PERMISSION" || res.code === "NOT_A_MEMBER" ? 403 : res.code === "RATE_LIMITED" ? 429 : 400;
    return Response.json(res, { status, headers: PRIVATE });
  }
  if (sp.get("format") !== "csv") return Response.json(res, { headers: PRIVATE });

  const [locale, t] = await Promise.all([getLocale(), getTranslations("accounting.reports")]);
  const table = reportTable(report, res.data, locale);
  const csv = toCsv(table.columns.map((c) => t(`columns.${c}`)), table.rows);
  const stamp = (sp.get("to") ?? sp.get("as_of") ?? new Date().toISOString().slice(0, 10)).replace(/[^0-9-]/g, "");
  return new Response(csv, {
    headers: {
      ...PRIVATE,
      "Content-Type": "text/csv; charset=utf-8",
      "Content-Disposition": `attachment; filename="${report}-${stamp}.csv"`,
    },
  });
}
