import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { OpeningBalances } from "@/features/accounting/components/OpeningBalances";
import { OPENING_BLOCKED_KEYS } from "@/features/accounting/components/system-keys";
import { accountingService } from "@/features/accounting/service";
import { getShell } from "../../shell-data";

export default function Page({ params }: PageProps<"/[companyId]/accounting/opening">) {
  return (
    <Suspense fallback={null}>
      <Body params={params} />
    </Suspense>
  );
}

async function Body({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const shell = await getShell(companyId);
  if (!shell?.can.opening) return <NoPermission />;
  const [t, accounts] = await Promise.all([getTranslations("accounting"), accountingService.listAccounts(companyId)]);
  // opening_balances_* refuse these as rows (row error account/not_allowed); the screen flags them before sending.
  const blockedCodes = accounts
    .filter((a) => a.systemKey !== null && OPENING_BLOCKED_KEYS.has(a.systemKey))
    .map((a) => a.code);
  return (
    <div className="mz-stack mz-stack--lg">
      <div>
        <Eyebrow>{t("eyebrow")}</Eyebrow>
        <h1 className="mz-h-page">{t("opening.title")}</h1>
      </div>
      <OpeningBalances companyId={companyId} blockedCodes={blockedCodes} />
    </div>
  );
}
