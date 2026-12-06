import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import type { IconName } from "@/components/ui/Icon";
import { NavCard, NavCardGrid } from "@/components/ui/NavCard";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { getShell } from "../shell-data";
import { canOpen } from "./stock-ctx";
import { RouteSkeleton } from "@/components/Loaders";

export default function InventoryPage({ params, searchParams }: PageProps<"/[companyId]/inventory">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="hub" />}>
      <Inventory params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Inventory({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const [t, shell] = await Promise.all([getTranslations("inventory"), getShell(companyId)]);
  // Links only mirror what the RPCs allow; each page checks again and the database decides.
  if (!shell?.can.inventory) return <NoPermission />;
  const sections: { key: string; href: string }[] = [
    { key: "items", href: "items" },
    { key: "categories", href: "categories" },
    { key: "units", href: "units" },
    { key: "priceLists", href: "price-lists" },
    { key: "labels", href: "labels" },
    ...(shell.can.itemsManage ? [{ key: "import", href: "items/import" }] : []),
    // stock documents (T003 9b): the same permission hints as their pages (stock-ctx canOpen)
    ...(canOpen(shell, "transfers") ? [{ key: "transfers", href: "transfers" }, { key: "writeOffs", href: "write-offs" }] : []),
    // manual stock vouchers (side task SV): issue and receipt, for whoever may read them (the pages and the RPCs decide the rest)
    ...(canOpen(shell, "vouchers") ? [{ key: "issueVouchers", href: "issue-vouchers" }, { key: "receiptVouchers", href: "receipt-vouchers" }] : []),
    ...(canOpen(shell, "counts") ? [{ key: "counts", href: "counts" }] : []),
    ...(canOpen(shell, "opening") ? [{ key: "opening", href: "opening" }] : []),
    // the company's warehouses: every inventory member reads them, settings.manage adds and edits (the page and the RPC decide)
    { key: "warehouses", href: "warehouses" },
    // the inventory reports (T003 9c): quantities for every inventory member, the valuation only with inventory.cost.view (its page decides)
    { key: "reports", href: "reports" },
    { key: "settings", href: `/${companyId}/settings/inventory` },
  ];
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("title")} intro={t("intro")} />
      <NavCardGrid label={t("title")}>
        {sections.map(({ key, href }) => (
          <NavCard key={key} icon={ICON[key] ?? "box"} title={t(`sections.${key}`)} description={t(`sections.${key}Desc`)}
            href={hrefWithBranch(href.startsWith("/") ? href : `/${companyId}/inventory/${href}`, currentBranchId(sp, shell.branches))} />
        ))}
      </NavCardGrid>
    </Stack>
  );
}

const ICON: Record<string, IconName> = {
  items: "box", categories: "folder", units: "ruler", priceLists: "tag", labels: "barcode", import: "upload", transfers: "truck",
  writeOffs: "trash", issueVouchers: "fileOut", receiptVouchers: "fileIn", counts: "clipboard", opening: "layers",
  warehouses: "warehouse", reports: "chart", settings: "settings",
};
