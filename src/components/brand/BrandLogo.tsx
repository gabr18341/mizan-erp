import { LOGO_GOLD, LOGO_INK, LOGO_LATIN, LOGO_VIEWBOX_FULL, LOGO_VIEWBOX_MARK } from "./logo-paths";

type Props = {
  /** "mark": the word ميزان with the scale. "full": adds the "MIZAN ERP" line under it. */
  variant?: "mark" | "full";
  /** Accessible name, normally t("brand.name"). */
  label: string;
  className?: string;
  /** Where the app shell shows it: the phone bar ("top", mz-logo--top) or the side menu ("side", mz-logo--side). */
  place?: "top" | "side";
};

/**
 * The Mizan logo as inline SVG: sharp at every size, no extra request, and coloured by CSS.
 * Colours come from --logo-ink, --logo-gold and --logo-latin (defaults: brand nile, gold and muted), set as CSS
 * (not fill attributes, where var() is not defined by the SVG spec), so a dark surface only overrides the variables.
 * variant="full" (with the Latin line) is for large sizes only: under ~150px high that line is unreadable.
 */
export function BrandLogo({ variant = "mark", label, className, place }: Props) {
  const full = variant === "full";
  return (
    <svg
      viewBox={full ? LOGO_VIEWBOX_FULL : LOGO_VIEWBOX_MARK}
      role="img"
      aria-label={label}
      focusable="false"
      className={["mz-logo", full ? "mz-logo--full" : "mz-logo--mark", place ? `mz-logo--${place}` : undefined, className].filter(Boolean).join(" ")}
    >
      <path style={{ fill: "var(--logo-ink, var(--nile))" }} fillRule="evenodd" d={LOGO_INK} />
      <path style={{ fill: "var(--logo-gold, var(--gold))" }} fillRule="evenodd" d={LOGO_GOLD} />
      {full ? <path style={{ fill: "var(--logo-latin, var(--muted))" }} fillRule="evenodd" d={LOGO_LATIN} /> : null}
    </svg>
  );
}
