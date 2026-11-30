import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { OpeningBalances } from "@/features/accounting/components/OpeningBalances";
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
  const t = await getTranslations("accounting");
  return (
    <div className="mz-stack mz-stack--lg">
      <div>
        <Eyebrow>{t("eyebrow")}</Eyebrow>
        <h1 className="mz-h-page">{t("opening.title")}</h1>
      </div>
      <OpeningBalances companyId={companyId} />
    </div>
  );
}
