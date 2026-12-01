import { getTranslations } from "next-intl/server";
import Link from "next/link";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Card } from "@/components/ui/Card";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { REPORT_KINDS } from "@/types/accounting";
import { getShell } from "../../shell-data";

export default function ReportsPage({ params }: PageProps<"/[companyId]/accounting/reports">) {
  return (
    <Suspense fallback={null}>
      <Reports params={params} />
    </Suspense>
  );
}

async function Reports({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const shell = await getShell(companyId);
  if (!shell?.can.reports) return <NoPermission />;
  const t = await getTranslations("accounting");
  return (
    <div className="mz-stack mz-stack--lg">
      <div>
        <Eyebrow>{t("eyebrow")}</Eyebrow>
        <h1 className="mz-h-page">{t("reports.title")}</h1>
      </div>
      <div className="mz-grid-2">
        {REPORT_KINDS.map((k) => (
          <Card key={k}>
            <h2 className="mz-h-feature">
              <Link className="mz-link" href={`/${companyId}/accounting/reports/${k}`}>{t(`reports.kinds.${k}`)}</Link>
            </h2>
          </Card>
        ))}
      </div>
    </div>
  );
}
