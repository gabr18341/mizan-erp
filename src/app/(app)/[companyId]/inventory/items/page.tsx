import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { z } from "zod";
import { NoPermission } from "@/components/NoPermission";
import { DownloadLink } from "@/components/ui/DownloadLink";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { Actions, NoPrint } from "@/components/ui/layout";
import { ItemsList } from "@/features/inventory/components/ItemsList";
import { inventoryService } from "@/features/inventory/service";
import type { ItemCursor, ItemFilters } from "@/types/inventory";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";
import { stockScope } from "../reports/report-ctx";

const cursorSchema = z.object({ name: z.string().max(300), id: z.uuid() });
const KINDS = ["stock", "service"] as const;

export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/items">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Body params={params} searchParams={searchParams} />
    </Suspense>
  );
}

function first(v: string | string[] | undefined): string | undefined {
  return Array.isArray(v) ? v[0] : v;
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const shell = await getShell(companyId);
  if (!shell?.can.inventory) return <NoPermission />;

  const category = z.uuid().safeParse(first(sp.category)).data;
  const kind = (KINDS as readonly string[]).includes(first(sp.kind) ?? "") ? (first(sp.kind) as ItemFilters["kind"]) : undefined;
  const statusRaw = first(sp.status);
  const status: NonNullable<ItemFilters["status"]> = statusRaw === "inactive" || statusRaw === "all" ? statusRaw : "active";
  let after: ItemCursor | null = null;
  const afterRaw = first(sp.after);
  if (afterRaw) {
    try { after = cursorSchema.parse(JSON.parse(afterRaw)); } catch { after = null; }
  }
  const brand = first(sp.brand)?.trim().slice(0, 100) || undefined;
  const filters: ItemFilters = { categoryId: category, kind, status, brand };

  const costVisible = shell.can.costView;
  const [t, te, categories, units, lists, costT, scope, brands] = await Promise.all([
    getTranslations("inventory.items"),
    getTranslations("exports"),
    inventoryService.listCategories(companyId),
    inventoryService.listUnits(companyId),
    inventoryService.listPriceLists(companyId),
    costVisible ? getTranslations("inventoryCost") : Promise.resolve(null),
    stockScope(shell, sp),
    inventoryService.listBrands(companyId),
  ]);
  // T007 Task 6: the quantities follow the shell's branch, as the inventory reports do
  const page = await inventoryService.itemsPage(companyId, filters, after, { costVisible, defaultListId: lists.find((l) => l.isDefault)?.id ?? null, branchId: scope.branchId });

  const base = `/${companyId}/inventory/items`;
  const keep = new URLSearchParams();
  if (category) keep.set("category", category);
  if (kind) keep.set("kind", kind);
  if (brand) keep.set("brand", brand);
  if (status !== "active") keep.set("status", status);
  if (scope.branchId) keep.set("branch", scope.branchId); // the pages keep the quantities' scope (R42)
  const link = (extra?: Record<string, string>) => {
    const q = new URLSearchParams(keep);
    for (const [k, v] of Object.entries(extra ?? {})) q.set(k, v);
    return `${base}${q.size ? `?${q}` : ""}`;
  };

  return (
    <div className="mz-stack mz-stack--lg">
      <div>
        <Eyebrow>{t("eyebrow")}</Eyebrow>
        <h1 className="mz-h-page">{t("title")}</h1>
      </div>
      {/* the Excel (CSV) of this list: the same filters and branch, every page of it (up to 20,000 items) */}
      <NoPrint><Actions><DownloadLink variant="button" href={`/api/inventory/items/export?company=${companyId}${keep.size ? `&${keep}` : ""}`}>{te("download")}</DownloadLink></Actions></NoPrint>
      <ItemsList
        companyId={companyId}
        rows={page.rows}
        costVisible={page.costVisible}
        costLabels={costT ? { avgColumn: costT("avgColumn"), lastColumn: costT("lastColumn"), title: costT("title"), avg: costT("avg"), last: costT("last"), none: costT("none") } : undefined}
        nextHref={page.next ? link({ after: JSON.stringify(page.next) }) : null}
        firstHref={after ? link() : null}
        filters={{ category: category ?? "", kind: kind ?? "", status, brand }}
        brands={brands}
        categories={categories}
        units={units}
        canManage={shell.can.itemsManage}
        branchId={shell.branches.find((b) => b.isActive)?.id}
        baseHref={base} // branch-free: ItemsList adds the branch to it with the filters
        onHandScope={scope.scopeLabel}
        currentBranch={scope.branchId}
      />
    </div>
  );
}
