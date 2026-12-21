/** The cookie that keeps the desktop side menu folded to its icons ("folded") or open ("open", the default) between pages. */
export const MENU_FOLD_COOKIE = "mz-menu";
export const isMenuFolded = (value: string | undefined) => value === "folded";
