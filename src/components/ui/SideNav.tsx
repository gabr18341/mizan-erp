"use client";

import Link from "next/link";
import { usePathname } from "next/navigation";
import { Icon } from "./Icon";
import type { NavItem } from "./nav";

/** Desktop navigation, on the right in RTL. Only enabled modules are passed in. */
export function SideNav({ items, label }: { items: NavItem[]; label: string }) {
  const pathname = usePathname();
  return (
    <nav className="mz-side" aria-label={label}>
      {items.map((item) => {
        const active = pathname === item.href || (item.id !== "home" && pathname.startsWith(`${item.href}/`));
        return (
          <Link key={item.id} href={item.href} className={`mz-side__item${active ? " is-active" : ""}`} aria-current={active ? "page" : undefined}>
            <Icon name={item.icon} />
            {item.label}
          </Link>
        );
      })}
    </nav>
  );
}
