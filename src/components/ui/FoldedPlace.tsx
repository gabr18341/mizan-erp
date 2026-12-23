"use client";

import { useLayoutEffect, useRef } from "react";
import { FOLD_PLACEHOLDER_SCRIPT, MENU_FOLD_COOKIE, isMenuFolded } from "@/lib/nav/menu-fold";

/**
 * Gives the shell's placeholder around it the folded menu's width when this browser keeps the menu folded. In a page the server sends, the
 * script does it before anything is painted; when React inserts the placeholder itself (a move into the company from another page) the
 * browser never runs that script, and the effect does it, before the paint too.
 */
export function FoldedPlace() {
  const ref = useRef<HTMLScriptElement>(null);
  useLayoutEffect(() => {
    const kept = document.cookie.split("; ").find((c) => c.startsWith(`${MENU_FOLD_COOKIE}=`))?.slice(MENU_FOLD_COOKIE.length + 1);
    if (isMenuFolded(kept)) ref.current?.parentElement?.classList.add("is-folded");
  }, []);
  return <script ref={ref} dangerouslySetInnerHTML={{ __html: FOLD_PLACEHOLDER_SCRIPT }} />;
}
