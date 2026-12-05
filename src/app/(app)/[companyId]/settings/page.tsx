import { getTranslations } from "next-intl/server";
import Link from "next/link";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Card } from "@/components/ui/Card";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { getShell } from "../shell-data";

export default function SettingsPage({ params }: PageProps<"/[companyId]/settings">) {
  return (
    <Suspense fallback={null}>
      <Settings params={params} />
    </Suspense>
  );
}

async function Settings({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const [t, shell] = await Promise.all([getTranslations("settings"), getShell(companyId)]);
  // Links only mirror what the RPCs allow; each page checks again and the database decides.
  const sections = [
    { key: "branches", allowed: shell?.can.settings },
    { key: "members", allowed: shell?.can.members },
    { key: "terminals", allowed: shell?.can.terminals },
    // T003 9c: the inventory section (permissions per role, negative stock); read by inventory members, changed by the owner
    { key: "inventory", allowed: shell?.can.settings },
    // the warehouses screen lives in the inventory section (it is also linked there); this is the owner's way to it from the settings
    { key: "warehouses", allowed: shell?.can.settings, href: `/${companyId}/inventory/warehouses` },
  ].filter((s) => s.allowed);
  if (sections.length === 0) return <NoPermission />;
  return (
    <div className="mz-stack mz-stack--lg">
      <div>
        <Eyebrow>{t("eyebrow")}</Eyebrow>
        <h1 className="mz-h-page">{t("title")}</h1>
      </div>
      <div className="mz-grid-2">
        {sections.map(({ key, href }) => (
          <Card key={key}>
            <h2 className="mz-h-feature">
              <Link className="mz-link" href={href ?? `/${companyId}/settings/${key}`}>
                {t(`${key}.title`)}
              </Link>
            </h2>
            <p className="mz-body">{t(`${key}Desc`)}</p>
          </Card>
        ))}
      </div>
    </div>
  );
}
