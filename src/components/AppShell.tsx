"use client";

import Link from "next/link";
import { useLocale, useTranslations } from "next-intl";
import { usePathname, useRouter, useSearchParams } from "next/navigation";
import { useState } from "react";
import type { ReactNode } from "react";
import { logoutAction } from "@/features/platform/actions";
import { AudienceProvider } from "@/lib/hooks/useAudience";
import { useActionMutation } from "@/lib/hooks/useActionMutation";
import type { ShellData } from "@/types/platform";
import type { RateInfo } from "@/types/accounting";
import { RateWidget } from "@/features/accounting/components/RateWidget";
import { LocaleToggle } from "./LocaleToggle";
import { Banner } from "./ui/Banner";
import { BottomNav } from "./ui/BottomNav";
import { Icon } from "./ui/Icon";
import { SideNav } from "./ui/SideNav";
import type { NavItem } from "./ui/nav";
import { BrandLogo } from "@/components/brand/BrandLogo";
import { searchWithBranch, shellBranch } from "@/lib/branch/current-branch";

/**
 * Desktop: SideNav on the right + top bar. Mobile: top bar + BottomNav (PRD 08 section 6).
 * `can.*` only decides which links appear; every action is authorized again by the RPCs.
 */
export function AppShell({
  data,
  rate = null,
  children,
}: {
  data: ShellData;
  /** Latest USD rate (null: none entered yet). */
  rate?: RateInfo | null;
  children: ReactNode;
}) {
  const t = useTranslations();
  const locale = useLocale();
  const router = useRouter();
  const logout = useActionMutation(logoutAction);
  const [rateOpen, setRateOpen] = useState(false);
  // The current branch (R42) lives in ?branch= so server pages can read it; no parameter = the same default as before.
  const pathname = usePathname();
  const search = useSearchParams();
  // one rule with the inventory reports (shellBranch): no parameter is the company, all of a limited member's branches, or his one branch
  const scope = shellBranch(search, data);
  const branchId = scope.shown;
  const setBranchId = (id: string) => {
    const next = searchWithBranch(search.toString(), id === "all" ? null : id);
    router.replace(next ? `${pathname}?${next}` : pathname, { scroll: false });
  };
  const { company } = data;

  // Only modules that exist and are enabled appear (D5).
  const items: NavItem[] = [{ id: "home", href: `/${company.id}`, label: t("nav.home"), icon: "home" }];
  // The merchant's «دفعت مصروف» needs no accounting vocabulary; the accounting area is for whoever holds its permissions.
  if (data.can.expense) {
    items.push({ id: "expense", href: `/${company.id}/expense`, label: t("nav.expense"), icon: "wallet" });
  }
  if (data.can.accounts || data.can.journal || data.can.reports || data.can.vouchers || data.can.periods) {
    items.push({ id: "accounting", href: `/${company.id}/accounting`, label: t("nav.accounting"), icon: "ledger" });
  }
  // Sales: who sells, collects or follows debts (the till alone is the POS, not this area); every page checks again and the RPCs decide.
  if (data.can.salesCreate || data.can.salesPost || data.can.receiptPost || data.can.customersView) {
    items.push({ id: "sales", href: `/${company.id}/sales`, label: t("nav.sales"), icon: "receipt" });
  }
  // Inventory: any member who holds an inventory permission (or the till); every page checks again and the RPCs decide.
  if (data.can.inventory) {
    items.push({ id: "inventory", href: `/${company.id}/inventory`, label: t("nav.inventory"), icon: "box" });
  }
  if (data.can.settings || data.can.members || data.can.terminals) {
    items.push({ id: "settings", href: `/${company.id}/settings`, label: t("nav.settings"), icon: "settings" });
  }

  const banner = bannerFor(company.status, data.trialDaysLeft);

  return (
    <AudienceProvider role={data.role}>
      <div className="mz-shell">
        <a className="mz-skip" href="#main">
          {t("common.skipToContent")}
        </a>
        <header className="mz-top">
          <Link href={`/${company.id}`} className="mz-brand-link">
            <BrandLogo label={t("brand.name")} className="mz-logo--top" />
          </Link>
          <label className="mz-sr" htmlFor="company-switcher">
            {t("shell.company")}
          </label>
          <select
            id="company-switcher"
            className="mz-field__input"
            value={company.id}
            onChange={(e) => router.push(`/${e.target.value}`)}
          >
            {data.companies.map((c) => (
              <option key={c.id} value={c.id}>
                {c.name}
              </option>
            ))}
          </select>
          <label className="mz-sr" htmlFor="branch-switcher">
            {t("shell.branch")}
          </label>
          <select id="branch-switcher" className="mz-field__input" value={branchId} onChange={(e) => setBranchId(e.target.value)}>
            {scope.allOption ? <option value="all">{scope.allOption === "company" ? t("shell.allBranches") : t("shell.allMyBranches")}</option> : null}
            {data.branches.map((b) => (
              <option key={b.id} value={b.id}>
                {locale === "en" && b.nameEn ? b.nameEn : b.nameAr}
              </option>
            ))}
          </select>
          <span className="mz-top__spacer" />
          <RateWidget companyId={company.id} rate={rate} canEdit={data.can.rates} open={rateOpen} onOpenChange={setRateOpen} />
          <LocaleToggle />
          <button
            type="button"
            className="mz-btn"
            onClick={async () => {
              // Leave only once signOut succeeded; otherwise stay and say so.
              const res = await logout.mutateAsync(undefined).catch(() => null);
              if (res?.ok) {
                router.replace("/login");
                router.refresh();
              }
            }}
          >
            <Icon name="logout" />
            {t("auth.logout")}
          </button>
        </header>
        <SideNav items={items} label={t("shell.nav")} branchId={scope.current} />
        <main id="main" className="mz-main">
          <div className="mz-stack mz-stack--lg">
            {logout.isError || (logout.data && !logout.data.ok) ? <Banner tone="error">{t("shell.logoutFailed")}</Banner> : null}
            {banner ? (
              <Banner tone={banner.tone}>{t(banner.key, { days: Math.max(0, data.trialDaysLeft ?? 0) })}</Banner>
            ) : null}
            {/* I3: the permissions could not be read; the menus show only Home until a reload reads them */}
            {data.permissionsUnavailable ? <Banner tone="warn">{t("shell.permissionsUnavailable")}</Banner> : null}
            {rate?.stale ? (
              <Banner
                tone="warn"
                action={
                  data.can.rates ? (
                    <button type="button" className="mz-btn" onClick={() => setRateOpen(true)}>
                      {t("rate.updateNow")}
                    </button>
                  ) : null
                }
              >
                {t("rate.stale")}
              </Banner>
            ) : null}
            {children}
          </div>
        </main>
        <BottomNav items={items} label={t("shell.mobileNav")} branchId={scope.current} />
      </div>
    </AudienceProvider>
  );
}

function bannerFor(status: ShellData["company"]["status"], days: number | null) {
  if (status === "trial") {
    return days !== null && days <= 0
      ? ({ tone: "warn", key: "banner.trialEnded" } as const)
      : ({ tone: "info", key: "banner.trial" } as const);
  }
  if (status === "past_due") return { tone: "warn", key: "banner.past_due" } as const;
  if (status === "read_only") return { tone: "info", key: "banner.read_only" } as const;
  if (status === "suspended") return { tone: "error", key: "banner.suspended" } as const;
  return null;
}
