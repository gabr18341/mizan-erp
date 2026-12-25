import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { ReturnBanner } from "@/components/ReturnBanner";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { MembersManager } from "@/features/platform/components/MembersManager";
import { platformService } from "@/features/platform/service";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function MembersPage({ params, searchParams }: PageProps<"/[companyId]/settings/members">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Members params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Members({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const { companyId } = await params;
  const shell = await getShell(companyId);
  if (!shell?.can.members) return <NoPermission />;
  const [t, members, progress] = await Promise.all([getTranslations("settings"), platformService.listMembers(companyId), platformService.memberProgress(companyId)]);
  return (
    <div className="mz-stack mz-stack--lg">
      <div>
        <Eyebrow>{t("eyebrow")}</Eyebrow>
        <h1 className="mz-h-page">{t("members.title")}</h1>
      </div>
      {/* opened from «more seats than the plan grants» (T005 Task 10b fix round 1, I2): the way back to «الاشتراك» */}
      <ReturnBanner companyId={companyId} searchParams={searchParams} />
      <MembersManager
        companyId={companyId}
        companyName={shell.company.name}
        currentUserId={shell.userId}
        members={members}
        branches={shell.branches}
        callerIsOwner={shell.role === "owner"}
        progress={progress}
      />
    </div>
  );
}
