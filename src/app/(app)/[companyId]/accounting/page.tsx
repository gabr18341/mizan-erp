import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import type { IconName } from "@/components/ui/Icon";
import { NavCard, NavCardGrid } from "@/components/ui/NavCard";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { getShell } from "../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function AccountingPage({ params }: PageProps<"/[companyId]/accounting">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="hub" />}>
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
    { key: "accounts", href: "accounts", icon: "tree", allowed: can?.accounts },
    { key: "journals", href: "journals", icon: "book", allowed: can?.journal },
    { key: "vouchers", href: "vouchers", icon: "swap", allowed: can?.vouchers },
    { key: "cash", href: "cash", icon: "bank", allowed: can?.accounts },
    { key: "periods", href: "periods", icon: "calendar", allowed: can?.periods },
    { key: "taxes", href: "taxes", icon: "percent", allowed: can?.accountingSettings },
    { key: "opening", href: "opening", icon: "layers", allowed: can?.opening },
    { key: "reports", href: "reports", icon: "chart", allowed: can?.reports },
  ].filter((s) => s.allowed) as { key: string; href: string; icon: IconName }[];
  if (sections.length === 0) return <NoPermission />;
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("title")} intro={t("intro")} />
      <NavCardGrid label={t("title")}>
        {sections.map(({ key, href, icon }) => (
          <NavCard key={key} href={`/${companyId}/accounting/${href}`} icon={icon} title={t(`sections.${key}`)} description={t(`sections.${key}Desc`)} />
        ))}
      </NavCardGrid>
    </Stack>
  );
}
