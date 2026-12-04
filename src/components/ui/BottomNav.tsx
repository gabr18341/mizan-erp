"use client";

import Link from "next/link";
import { usePathname } from "next/navigation";
import { Icon } from "./Icon";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import type { NavItem } from "./nav";

/** Mobile navigation: at most five items, icon above a 12px label, 44px touch targets. */
export function BottomNav({ items, label, branchId = null }: { items: NavItem[]; label: string; /** The current branch (R42): links carry it as ?branch=, so the next page keeps it. */ branchId?: string | null }) {
  const pathname = usePathname();
  return (
    <nav className="mz-bottom" aria-label={label}>
      {items.slice(0, 5).map((item) => {
        const active = pathname === item.href || (item.id !== "home" && pathname.startsWith(`${item.href}/`));
        return (
          <Link key={item.id} href={hrefWithBranch(item.href, branchId)} className={`mz-bottom__item${active ? " is-active" : ""}`} aria-current={active ? "page" : undefined}>
            <Icon name={item.icon} />
            {item.label}
          </Link>
        );
      })}
    </nav>
  );
}
