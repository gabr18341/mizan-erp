import { getLocale } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { InventorySettings } from "@/features/inventory/components/settings/InventorySettings";
import { myInventoryPermissions } from "@/features/inventory/components/settings/settings-data";
import { OVERRIDABLE } from "@/features/inventory/schemas";
import { reasonAccountOptions } from "@/features/inventory/components/settings/settings-model";
import { reportService, settingsService, stockService } from "@/features/inventory/service";
import { accountingService } from "@/features/accounting/service";
import { ReturnBanner } from "@/components/ReturnBanner";
import { Stack } from "@/components/ui/layout";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function Page({ params, searchParams }: PageProps<"/[companyId]/settings/inventory">) {
  return <Suspense fallback={<RouteSkeleton variant="form" />}><Body params={params} searchParams={searchParams} /></Suspense>;
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const { companyId } = await params;
  const shell = await getShell(companyId);
  // every inventory member reads this section; only the owner changes it (the RPCs refuse anyone else)
  if (!shell?.can.inventory && !shell?.can.settings) return <NoPermission />;
  // the reasons of the manual stock vouchers: read by whoever may read vouchers, edited by accounting.settings.manage (owner, accountant: the RPC decides)
  const readReasons = shell.can.stockVoucher || shell.can.stockVoucherPost || shell.can.costView;
  const [locale, negativeAllowed, matrix, reasons, accounts] = await Promise.all([
    getLocale(),
    reportService.negativeStockAllowed(companyId),
    // the company's overrides are readable only with settings.manage (RLS): nobody else is shown a roles table that would omit them
    shell.can.settings ? settingsService.permissionMatrix(companyId) : Promise.resolve(null),
    readReasons ? stockService.voucherReasons(companyId) : Promise.resolve(null),
    shell.can.accountingSettings ? accountingService.listAccounts(companyId) : Promise.resolve([]),
  ]);
  return (
    <Stack gap="lg">
    {/* sent here to add a voucher reason or link it to an account (nav N3): the way back */}
    <ReturnBanner companyId={companyId} searchParams={searchParams} />
    <InventorySettings data={{
      companyId, isOwner: shell.role === "owner", negativeAllowed, mine: myInventoryPermissions(shell.can),
      reasons: reasons && reasons.ok ? reasons.data : null, reasonAccounts: reasonAccountOptions(accounts), canManageReasons: shell.can.accountingSettings,
      matrix: matrix && {
        roles: matrix.roles.filter((r) => matrix.cells.some((c) => c.role === r.code)).map((r) => ({ code: r.code, name: locale === "en" && r.nameEn ? r.nameEn : r.nameAr })),
        permissions: [...OVERRIDABLE], cells: matrix.cells,
      },
    }} />
    </Stack>
  );
}
