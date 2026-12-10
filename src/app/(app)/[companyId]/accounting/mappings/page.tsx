import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { ReturnBanner } from "@/components/ReturnBanner";
import { RouteSkeleton } from "@/components/Loaders";
import { PageHeader } from "@/components/ui/text";
import { Stack } from "@/components/ui/layout";
import { MappingsManager } from "@/features/accounting/components/MappingsManager";
import { accountingService } from "@/features/accounting/service";
import { getShell } from "../../shell-data";

/** «ربط الحسابات» (nav round N4 item 2): the accounts the automatic operations post to; accounting.accounts.manage (the RPC decides). */
export default function Page({ params, searchParams }: PageProps<"/[companyId]/accounting/mappings">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Body params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const { companyId } = await params;
  const shell = await getShell(companyId);
  if (!shell?.can.accounts) return <NoPermission />;
  const [t, accounts, mappings] = await Promise.all([
    getTranslations("accounting"), accountingService.listAccounts(companyId), accountingService.listMappings(companyId),
  ]);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("mappings.title")} intro={t("mappings.intro")} />
      <ReturnBanner companyId={companyId} searchParams={searchParams} />
      <MappingsManager companyId={companyId} accounts={accounts} mappings={mappings} isOwner={shell.role === "owner"} costView={shell.can.costView}
        branches={shell.branches.filter((b) => b.isActive).map((b) => ({ id: b.id, name: b.nameAr }))} />
    </Stack>
  );
}
