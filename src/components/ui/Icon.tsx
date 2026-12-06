// Line icons, 1.5px stroke (design system section 4). Directional icons would flip in RTL; these are object icons.
// The drawings live in icon-paths.ts and reach the page once, as the sprite the root layout renders (IconSprite); an icon is a
// <use> of its symbol. Before this, every client component that showed an icon shipped the whole list in its bundle (twice per page).
import type { ICON_PATHS } from "./icon-paths";

export type IconName = keyof typeof ICON_PATHS;

/** Decorative (aria-hidden): the text next to it names the thing. `flip` mirrors a directional icon in RTL. */
export function Icon({ name, size = "md", flip }: { name: IconName; size?: "sm" | "md" | "lg"; flip?: boolean }) {
  const cls = ["mz-icon", size !== "md" ? `mz-icon--${size}` : "", flip ? "mz-icon--flip" : ""].filter(Boolean).join(" ");
  return (
    <svg className={cls} viewBox="0 0 24 24" aria-hidden="true" focusable="false">
      <use href={`#mz-i-${name}`} />
    </svg>
  );
}
