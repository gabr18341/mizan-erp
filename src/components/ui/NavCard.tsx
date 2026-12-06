import Link from "next/link";
import { useId } from "react";
import type { ReactNode } from "react";
import { Icon } from "./Icon";
import type { IconName } from "./Icon";
import { LinkPending } from "./LinkPending";

/**
 * A section of a hub page (المخزون، الحسابات، الإعدادات، …): the whole card is the link (a 44px+ target, not only its title),
 * with an icon tile, a title, a one-line description and a forward chevron that turns into a spinner while the page loads.
 * The link is named by its title alone and described by the description, so a screen reader (and getByRole) reads "المخازن".
 */
export function NavCard({ href, icon, title, description, badge, testId }: {
  href: string; icon: IconName; title: ReactNode; description?: ReactNode; badge?: ReactNode; testId?: string;
}) {
  const id = useId();
  return (
    <Link href={href} className="mz-navcard" data-testid={testId} aria-labelledby={`${id}-t`} aria-describedby={description ? `${id}-d` : undefined}>
      <span className="mz-navcard__icon"><Icon name={icon} /></span>
      <span className="mz-navcard__text">
        <span className="mz-navcard__title"><span id={`${id}-t`}>{title}</span>{badge ? <span className="mz-navcard__badge">{badge}</span> : null}</span>
        {description ? <span className="mz-navcard__desc" id={`${id}-d`}>{description}</span> : null}
      </span>
      <span className="mz-navcard__go"><LinkPending idle={<Icon name="chevron" size="sm" flip />} /></span>
    </Link>
  );
}

/** The grid of a hub page: one column on a phone, two from 640px, three on a wide screen. `label` names the list. */
export function NavCardGrid({ label, children }: { label?: string; children: ReactNode }) {
  return <nav className="mz-navcards" aria-label={label}>{children}</nav>;
}
