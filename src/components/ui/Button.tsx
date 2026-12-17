import Link from "next/link";
import type { ButtonHTMLAttributes, ReactNode } from "react";
import { Icon } from "./Icon";
import type { IconName } from "./Icon";
import { LinkPending } from "./LinkPending";
import { Spinner } from "./Spinner";

type Variant = "primary" | "secondary" | "ghost" | "danger";

const VARIANT: Record<Variant, string> = {
  primary: "mz-btn mz-btn--primary",
  secondary: "mz-btn",
  ghost: "mz-btn mz-btn--ghost",
  danger: "mz-btn mz-btn--danger",
};

/** `icon`: a line icon before the label (decorative: the label names the action). */
type Common = { variant?: Variant; block?: boolean; icon?: IconName; children: ReactNode };
/** `data-testid` reaches the link too (final fix wave: the link branch dropped it, so e2e/hr.spec.ts never found «employee-add»). */
type AsLink = Common & { href: string; "data-testid"?: string };
type AsButton = Common & Omit<ButtonHTMLAttributes<HTMLButtonElement>, "children"> & {
  href?: undefined;
  /** Request in flight: the button is disabled (no double submit), marked busy, shows a spinner and `pendingLabel` when given. */
  pending?: boolean;
  pendingLabel?: string;
};

/**
 * One primary button per screen (design system). Renders a link when `href` is given; a link-button shows a spinner while its
 * navigation is on its way.
 */
export function Button(props: AsLink | AsButton) {
  const cls = (v: Variant | undefined, block: boolean | undefined) =>
    [VARIANT[v ?? "secondary"], block ? "mz-btn--block" : ""].filter(Boolean).join(" ");
  const iconOf = (name: IconName | undefined) => (name ? <Icon name={name} size="sm" /> : null);
  if (props.href !== undefined) {
    return (
      <Link href={props.href} className={cls(props.variant, props.block)} data-testid={props["data-testid"]}>
        <LinkPending idle={iconOf(props.icon)} />
        {props.children}
      </Link>
    );
  }
  const { variant, block, children, pending, pendingLabel, disabled, icon, ...rest } = props;
  return (
    <button type="button" className={cls(variant, block)} disabled={disabled || pending} aria-busy={pending ? true : undefined} {...rest}>
      {pending ? <Spinner size="sm" /> : iconOf(icon)}
      {pending && pendingLabel ? pendingLabel : children}
    </button>
  );
}
