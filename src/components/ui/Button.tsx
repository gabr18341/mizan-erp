import Link from "next/link";
import type { ButtonHTMLAttributes, ReactNode } from "react";

type Variant = "primary" | "secondary" | "ghost" | "danger";

const VARIANT: Record<Variant, string> = {
  primary: "mz-btn mz-btn--primary",
  secondary: "mz-btn",
  ghost: "mz-btn mz-btn--ghost",
  danger: "mz-btn mz-btn--danger",
};

type Common = { variant?: Variant; block?: boolean; children: ReactNode };
type AsLink = Common & { href: string };
type AsButton = Common & Omit<ButtonHTMLAttributes<HTMLButtonElement>, "children"> & {
  href?: undefined;
  /** Request in flight: the button is disabled (no double submit), marked busy, and shows `pendingLabel` when given. */
  pending?: boolean;
  pendingLabel?: string;
};

/** One primary button per screen (design system). Renders a link when `href` is given. */
export function Button(props: AsLink | AsButton) {
  const cls = (v: Variant | undefined, block: boolean | undefined) =>
    [VARIANT[v ?? "secondary"], block ? "mz-btn--block" : ""].filter(Boolean).join(" ");
  if (props.href !== undefined) {
    return (
      <Link href={props.href} className={cls(props.variant, props.block)}>
        {props.children}
      </Link>
    );
  }
  const { variant, block, children, pending, pendingLabel, disabled, ...rest } = props;
  return (
    <button type="button" className={cls(variant, block)} disabled={disabled || pending} aria-busy={pending ? true : undefined} {...rest}>
      {pending && pendingLabel ? pendingLabel : children}
    </button>
  );
}
