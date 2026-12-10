import { getLocale, getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { PosEntry } from "@/features/platform/components/PosEntry";
import { platformService } from "@/features/platform/service";
import { getShell } from "../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

// «نقطة البيع» (nav round N2): the way from the app into the till of THIS device: register it, wait for its approval, open it.
export default function PosEntryPage({ params }: PageProps<"/[companyId]/pos">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Entry params={params} />
    </Suspense>
  );
}

async function Entry({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const shell = await getShell(companyId);
  if (!shell?.can.posUse) return <NoPermission />;
  // the terminals the member can read (RLS: his branches); which one is this device is known in the browser only
  const [t, locale, terminals] = await Promise.all([getTranslations("posEntry"), getLocale(), platformService.listTerminals(companyId)]);
  const branches = shell.branches.map((b) => ({ id: b.id, name: locale === "en" && b.nameEn ? b.nameEn : b.nameAr, active: b.isActive }));
  return (
    <Stack gap="lg">
      <PageHeader title={t("title")} intro={t("intro")} />
      <PosEntry companyId={companyId} terminals={terminals} branches={branches} canApprove={shell.can.terminals} />
    </Stack>
  );
}
