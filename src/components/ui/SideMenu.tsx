"use client";

import Link from "next/link";
import { usePathname } from "next/navigation";
import { useId, useState } from "react";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import { activeNav } from "@/lib/nav/sections";
import type { NavArea } from "@/lib/nav/sections";
import { Icon } from "./Icon";

/** An area of the menu with its labels already translated (the caller's language). */
export type MenuArea = NavArea;

/**
 * The side menu's list (Prsso-style groups): each area is a link to its hub page, and an area with sections has a chevron
 * that opens them under it. The area of the current page starts open; the others start closed and the person opens what
 * they need. The current page is marked (aria-current) and every link keeps the current branch (?branch=, R42).
 */
export function SideMenu({ areas, label, toggleLabel, branchId = null, onNavigate }: {
  areas: MenuArea[];
  label: string;
  /** The name of an area's chevron, e.g. «أقسام المخزون». */
  toggleLabel: (area: string) => string;
  branchId?: string | null;
  /** Called when a link is followed (the phone drawer closes). */
  onNavigate?: () => void;
}) {
  const pathname = usePathname() ?? "";
  const base = useId();
  const current = activeNav(areas, pathname);
  // only what the person toggled; the rest follows the current page
  const [toggled, setToggled] = useState<Record<string, boolean>>({});
  return (
    <nav className="mz-menu" aria-label={label}>
      <ul className="mz-menu__list">
        {areas.map((a) => {
          const open = toggled[a.id] ?? current.area === a.id;
          const here = current.area === a.id;
          const subId = `${base}-${a.id}`;
          return (
            <li key={a.id} className="mz-menu__area">
              <div className="mz-menu__row">
                <Link
                  href={hrefWithBranch(a.href, branchId)}
                  className={`mz-menu__link${here && !current.section ? " is-active" : here ? " is-within" : ""}`}
                  aria-current={here && !current.section ? "page" : undefined}
                  onClick={onNavigate}
                >
                  <span className="mz-menu__icon"><Icon name={a.icon} /></span>
                  <span className="mz-menu__text">{a.label}</span>
                </Link>
                {a.sections.length > 0 ? (
                  <button
                    type="button"
                    className="mz-menu__toggle"
                    aria-expanded={open}
                    aria-controls={subId}
                    aria-label={toggleLabel(a.label)}
                    onClick={() => setToggled((t) => ({ ...t, [a.id]: !open }))}
                  >
                    <Icon name="chevronDown" size="sm" />
                  </button>
                ) : null}
              </div>
              {a.sections.length > 0 ? (
                <ul id={subId} className="mz-menu__sub" hidden={!open}>
                  {a.sections.map((s) => {
                    const active = here && current.section === s.key;
                    return (
                      <li key={s.key}>
                        <Link
                          href={hrefWithBranch(s.href, branchId)}
                          className={`mz-menu__sublink${active ? " is-active" : ""}`}
                          aria-current={active ? "page" : undefined}
                          onClick={onNavigate}
                        >
                          <Icon name={s.icon} size="sm" />
                          <span className="mz-menu__text">{s.label}</span>
                        </Link>
                      </li>
                    );
                  })}
                </ul>
              ) : null}
            </li>
          );
        })}
      </ul>
    </nav>
  );
}
