"use client";

import Link from "next/link";
import { usePathname } from "next/navigation";
import { Icon } from "./Icon";
import type { NavItem } from "./nav";

/** Mobile navigation: at most five items, icon above a 12px label, 44px touch targets. */
export function BottomNav({ items, label }: { items: NavItem[]; label: string }) {
  const pathname = usePathname();
  return (
    <nav className="mz-bottom" aria-label={label}>
      {items.slice(0, 5).map((item) => {
        const active = pathname === item.href || (item.id !== "home" && pathname.startsWith(`${item.href}/`));
        return (
          <Link key={item.id} href={item.href} className={`mz-bottom__item${active ? " is-active" : ""}`} aria-current={active ? "page" : undefined}>
            <Icon name={item.icon} />
            {item.label}
          </Link>
        );
      })}
    </nav>
  );
}
