import { ICON_PATHS } from "./icon-paths";

/** Every icon's drawing, once per page, as <symbol>s that <Icon> uses. Rendered by the root layout (server only, no JS). */
export function IconSprite() {
  return (
    <svg width="0" height="0" aria-hidden="true" focusable="false" style={{ position: "absolute", overflow: "hidden" }}>
      {(Object.keys(ICON_PATHS) as (keyof typeof ICON_PATHS)[]).map((name) => (
        <symbol key={name} id={`mz-i-${name}`} viewBox="0 0 24 24">
          <path d={ICON_PATHS[name]} />
        </symbol>
      ))}
    </svg>
  );
}
