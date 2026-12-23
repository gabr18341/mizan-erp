/** The cookie that keeps the desktop side menu folded to its icons ("folded") or open ("open", the default) between pages. */
export const MENU_FOLD_COOKIE = "mz-menu";
export const isMenuFolded = (value: string | undefined) => value === "folded";

/**
 * Run by the browser where it stands, in the shell's placeholder (ShellSkeleton): the placeholder is kept the same for everyone, so that it can
 * be prefetched and shown before the server has read anything, and takes the folded width from the cookie itself. Without it a folded menu's
 * place would be drawn wide and then shrink when the shell comes.
 */
export const FOLD_PLACEHOLDER_SCRIPT = `if(/(?:^|; )${MENU_FOLD_COOKIE}=folded(?:;|$)/.test(document.cookie))document.currentScript.parentElement.classList.add("is-folded")`;

/** The B key of Ctrl+B: by its letter, or by its place on a keyboard set to Arabic (there it types «لا», never "b"). */
export const isKeyB = (e: { key: string; code: string }) => e.key.toLowerCase() === "b" || (e.code === "KeyB" && !/^[\x20-\x7e]$/.test(e.key));
