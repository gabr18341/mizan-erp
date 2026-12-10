import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { ApprovalPinSettings } from "@/features/platform/components/ApprovalPinSettings";
import { platformService } from "@/features/platform/service";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";
import { canApproveAnything, canOpenSettingsHub } from "@/lib/nav/sections";
import { RETURN_PARAM, safeReturnPath } from "@/lib/nav/return-path";

// The signed-in member's OWN approval PIN (nav round N2): the secret an approver types in the back office's approval dialogs
// (discount, credit over the limit, write-off, transfer shortage). Distinct from the offline POS PIN (settings/pos-pin).
export default function ApprovalPinPage({ params, searchParams }: PageProps<"/[companyId]/settings/approval-pin">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <ApprovalPin params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function ApprovalPin({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const shell = await getShell(companyId);
  // a hint like the menu's: member_set_pin itself only needs an active membership
  if (!shell || !canApproveAnything(shell.can)) return <NoPermission />;
  // which form: a first PIN, or a change with the current one (my_pin_status, nav round N4 item 7)
  const [t, status] = await Promise.all([getTranslations("settings"), platformService.myPinStatus(companyId)]);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={canOpenSettingsHub(shell.can) ? t("eyebrow") : undefined} title={t("approvalPin.title")} />
      <ApprovalPinSettings companyId={companyId} status={status} back={safeReturnPath(sp[RETURN_PARAM], companyId)} />
    </Stack>
  );
}
