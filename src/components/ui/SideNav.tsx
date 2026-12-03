"use client";

import Link from "next/link";
import { usePathname } from "next/navigation";
import { Icon } from "./Icon";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import type { NavItem } from "./nav";

/** Desktop navigation, on the right in RTL. Only enabled modules are passed in. */
export function SideNav({ items, label, branchId = null }: { items: NavItem[]; label: string; /** The current branch (R42): links carry it as ?branch=, so the next page keeps it. */ branchId?: string | null }) {
  const pathname = usePathname();
  return (
    <nav className="mz-side" aria-label={label}>
      {items.map((item) => {
        const active = pathname === item.href || (item.id !== "home" && pathname.startsWith(`${item.href}/`));
        return (
          <Link key={item.id} href={hrefWithBranch(item.href, branchId)} className={`mz-side__item${active ? " is-active" : ""}`} aria-current={active ? "page" : undefined}>
            <Icon name={item.icon} />
            {item.label}
          </Link>
        );
      })}
    </nav>
  );
}
