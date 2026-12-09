"use client";

import Link from "next/link";
import { usePathname } from "next/navigation";
import { useTranslations } from "next-intl";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import { navTrail } from "@/lib/nav/sections";
import type { NavArea } from "@/lib/nav/sections";
import { Icon } from "./Icon";

/**
 * The bar above every page of the app: a back button to the step before, then the trail (Home / area / section / page).
 * It reads the same menu as the side menu, so it names a page the way the menu does; links keep the current branch.
 * Home has nothing before it, so the bar is left out there.
 */
export function PageTrail({ areas, branchId = null }: { areas: NavArea[]; branchId?: string | null }) {
  const t = useTranslations();
  const pathname = usePathname();
  const crumbs = navTrail(areas, pathname).map((c) => ({ ...c, label: t(c.label) }));
  if (crumbs.length < 2) return null;
  const up = crumbs[crumbs.length - 2];
  return (
    <div className="mz-trail mz-no-print">
      <Link href={hrefWithBranch(up.href, branchId)} className="mz-trail__back" aria-label={t("shell.back", { name: up.label })} title={up.label}>
        <Icon name="arrowBack" flip />
      </Link>
      <nav aria-label={t("shell.trail")}>
        <ol className="mz-trail__list">
          {crumbs.map((c, i) => {
            const last = i === crumbs.length - 1;
            return (
              <li key={c.href} className="mz-trail__item">
                {last ? (
                  <span className="mz-trail__current" aria-current="page">{c.label}</span>
                ) : (
                  <Link href={hrefWithBranch(c.href, branchId)} className="mz-trail__link">{c.label}</Link>
                )}
              </li>
            );
          })}
        </ol>
      </nav>
    </div>
  );
}
