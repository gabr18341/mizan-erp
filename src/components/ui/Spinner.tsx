/** A small ring that turns while something is on its way (a button's request, a link's navigation). Decorative: the busy state is announced by its owner (aria-busy, a status line). */
export function Spinner({ size = "md" }: { size?: "sm" | "md" }) {
  return <span className={size === "sm" ? "mz-spinner mz-spinner--sm" : "mz-spinner"} aria-hidden="true" />;
}
