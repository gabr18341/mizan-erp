import { getTranslations } from "next-intl/server";
import Link from "next/link";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Card } from "@/components/ui/Card";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { getShell } from "../shell-data";

export default function AccountingPage({ params }: PageProps<"/[companyId]/accounting">) {
  return (
    <Suspense fallback={null}>
      <Accounting params={params} />
    </Suspense>
  );
}

async function Accounting({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const [t, shell] = await Promise.all([getTranslations("accounting"), getShell(companyId)]);
  const can = shell?.can;
  // Links only mirror what the RPCs allow; each page checks again and the database decides.
  const sections = [
    { key: "accounts", href: "accounts", allowed: can?.accounts },
    { key: "journals", href: "journals", allowed: can?.journal },
    { key: "vouchers", href: "vouchers", allowed: can?.vouchers },
    { key: "cash", href: "cash", allowed: can?.accounts },
    { key: "periods", href: "periods", allowed: can?.periods },
    { key: "taxes", href: "taxes", allowed: can?.accountingSettings },
    { key: "opening", href: "opening", allowed: can?.opening },
    { key: "reports", href: "reports", allowed: can?.reports },
  ].filter((s) => s.allowed);
  if (sections.length === 0) return <NoPermission />;
  return (
    <div className="mz-stack mz-stack--lg">
      <div>
        <Eyebrow>{t("eyebrow")}</Eyebrow>
        <h1 className="mz-h-page">{t("title")}</h1>
        <p className="mz-body">{t("intro")}</p>
      </div>
      <div className="mz-grid-2">
        {sections.map(({ key, href }) => (
          <Card key={key}>
            <h2 className="mz-h-feature">
              <Link className="mz-link" href={`/${companyId}/accounting/${href}`}>
                {t(`sections.${key}`)}
              </Link>
            </h2>
            <p className="mz-body">{t(`sections.${key}Desc`)}</p>
          </Card>
        ))}
      </div>
    </div>
  );
}
