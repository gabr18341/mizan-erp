"use client";

import { useLayoutEffect } from "react";

const STYLE_ID = "mz-print-scope-page";

/**
 * Puts a page's print rules on the document only while that page is shown (I4-1). With cacheComponents Next keeps a visited page
 * mounted but hidden (React Activity): a rendered <style> would stay in the document and keep applying to every page printed later.
 * A layout effect is cleaned up synchronously when Activity hides the page and when it unmounts, so the class on <html> and the
 * one @page rule are removed before the next page shows, and put back when the page is shown again (Back). A change of `pageCss`
 * (another label size) replaces the rule: there is never more than one. A page restored from the back/forward cache keeps the DOM
 * it had, which is the labels page's own state.
 */
export function usePrintScope(className: string | null, pageCss: string | null, opts: { pageNumbers?: boolean } = {}): void {
  const pageNumbers = opts.pageNumbers ?? false;
  useLayoutEffect(() => {
    if (!className) return;
    const root = document.documentElement;
    root.classList.add(className);
    let style: HTMLStyleElement | null = null;
    if (pageCss) {
      document.getElementById(STYLE_ID)?.remove();
      style = document.createElement("style");
      style.id = STYLE_ID;
      style.textContent = `@media print { @page { ${pageCss}${pageNumbers ? ` ${pageNumberCss(root.lang)}` : ""} } }`;
      document.head.appendChild(style);
    }
    return () => {
      root.classList.remove(className);
      style?.remove();
    };
  }, [className, pageCss, pageNumbers]);
}

/**
 * «Page 1 of 3» in the bottom margin of every printed page, in the page's language (unified printing; an @page margin box, Chrome 131+:
 * a browser without margin boxes prints no number and nothing else changes). Fixed words only: no outside text goes into the CSS string.
 */
export function pageNumberCss(lang: string): string {
  const [page, of] = lang.startsWith("en") ? ["Page", "of"] : ["صفحة", "من"];
  return `@bottom-center { content: "${page} " counter(page) " ${of} " counter(pages); font: 8pt system-ui, sans-serif; color: #444; }`;
}
