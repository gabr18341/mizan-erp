// Printing a standalone HTML document (the receipt 58/80 mm, the Z report 80 mm / A4) from the till and the office (TRD 04 §9).
//
// Until 2026-12 the document was written into a hidden iframe and the frame's print() was called. Phone browsers (Chrome on Android,
// Safari on iOS) do not print a sub-frame: they print the top page, so the cashier got the till screen instead of the receipt. The
// document is now printed IN the top document, with nothing about it changed:
//  * its <html> (head with its <style>, and body) is imported whole into the (closed) shadow root of one element added to <body>. The shadow root
//    keeps the document's CSS to the document and keeps the page's CSS (Tailwind preflight, the app's rules) out of it; the host resets
//    every inherited property (all: initial), so the document starts from the same initial values as in a frame of its own;
//  * a <style> in <head> hides that element on screen (the till is never touched while it waits) and, in print media only, hides every
//    other child of <body>, zeroes <html>/<body> and gives them the document's direction; the document's @page rules are copied there
//    (@page is not applied from a shadow tree), so the page size and margins are the document's own;
//  * document.title is the document's while it waits (the name a phone gives the PDF), and put back.
// What the printer gets is therefore the same layout as the frame printed (proved by e2e/pos-print.spec.ts: same PDF pages, same drawing,
// same pixels, for the receipts and both Z reports).
//
// When it is removed: a desktop print dialog blocks print() and fires afterprint before print() returns: removed then. A phone opens its
// print sheet after print() has returned and may lay the page out again while the sheet is open (Safari dispatches afterprint after each
// pass), so there the element stays (invisible on screen) until the cashier next touches or types on the page, the next print, or the page
// is left. The promise resolves once print() has returned: the sale flow never waits for the sheet. It never rejects.
const HOST_TAG = "mizan-print";
const HOST_ID = "mizan-print-root";
const STYLE_ID = "mizan-print-style";

/** The removal of the document still installed (one at a time). */
let installed: (() => void) | null = null;

/** The @page rules of the document's style sheets, verbatim (the templates' rules hold no nested braces). */
export function pageRules(css: string): string[] {
  return css.match(/@page\b[^{]*\{[^{}]*\}/g) ?? [];
}

/** The top document's print rules while a document waits to be printed (exported for the unit test). */
export function printCss(dir: "rtl" | "ltr", pages: string[]): string {
  return `@media not print { #${HOST_ID} { display: none !important; } }
@media print {
  html, body { margin: 0 !important; padding: 0 !important; border: 0 !important; width: auto !important; min-width: 0 !important; max-width: none !important;
    height: auto !important; min-height: 0 !important; max-height: none !important; overflow: visible !important; display: block !important;
    position: static !important; background: none !important; transform: none !important; filter: none !important; zoom: 1 !important; direction: ${dir} !important; }
  body > :not(#${HOST_ID}) { display: none !important; }
  #${HOST_ID} { all: initial !important; display: block !important; }
}
${pages.join("\n")}`;
}

const settle = (img: HTMLImageElement, ms: number) =>
  Promise.race([typeof img.decode === "function" ? img.decode().catch(() => undefined) : Promise.resolve(), new Promise((r) => setTimeout(r, ms))]);

/**
 * Prints `html` (a standalone document: <!doctype html><html lang dir><head><style>…</style></head><body>…</body></html>) with the
 * browser's print dialog, on desktop and phone browsers, offline. Resolves once print() has returned; never rejects.
 */
export async function printHtml(html: string, doc: Document = document): Promise<void> {
  installed?.();
  const win = doc.defaultView;
  if (!win) return;
  let remove = () => {};
  try {
    const parsed = new win.DOMParser().parseFromString(html, "text/html");
    const root = doc.importNode(parsed.documentElement, true);
    const host = doc.createElement(HOST_TAG);
    host.id = HOST_ID;
    host.setAttribute("aria-hidden", "true");
    // closed: nothing that walks the page into open shadow roots (test tools, extensions) finds a second <body> or the receipt's text
    const shadow = host.attachShadow({ mode: "closed" });
    shadow.append(root);
    const style = doc.createElement("style");
    style.id = STYLE_ID;
    style.textContent = printCss(parsed.documentElement.getAttribute("dir") === "rtl" ? "rtl" : "ltr",
      Array.from(parsed.querySelectorAll("style")).flatMap((s) => pageRules(s.textContent ?? "")));
    const title = doc.title;
    const ownTitle = parsed.title;
    const active = doc.activeElement as HTMLElement | null;

    let done = false;
    const onInput = () => remove();
    const listen = (on: boolean) => {
      const m = on ? "addEventListener" : "removeEventListener";
      doc[m]("pointerdown", onInput, true);
      doc[m]("keydown", onInput, true);
      win[m]("pagehide", onInput);
    };
    remove = () => {
      if (done) return;
      done = true;
      if (installed === remove) installed = null;
      listen(false);
      win.removeEventListener("afterprint", onAfterPrint);
      host.remove();
      style.remove();
      if (ownTitle && doc.title === ownTitle) doc.title = title;
    };
    let inPrint = false;
    // afterprint while print() is still running = a blocking dialog that has closed: the job is done
    const onAfterPrint = () => { if (inPrint) remove(); };

    doc.head.appendChild(style);
    doc.body.appendChild(host);
    installed = remove;
    if (ownTitle) doc.title = ownTitle;
    // the logo (a data URL) is decoded before the dialog, as a frame's load event waited for it
    await Promise.all(Array.from(shadow.querySelectorAll("img")).map((img) => settle(img, 1500)));
    if (done) return; // another print replaced this one meanwhile
    if (typeof win.print !== "function") return remove();
    win.addEventListener("afterprint", onAfterPrint);
    inPrint = true;
    try {
      win.print();
    } finally {
      inPrint = false;
    }
    if (!done) listen(true);
    // the till's focus stays where it was (the scan field): put it back if the dialog took it
    if (active && active !== doc.body && active.isConnected && (doc.activeElement === null || doc.activeElement === doc.body)) active.focus({ preventScroll: true });
    await new Promise((r) => setTimeout(r, 0));
  } catch {
    remove();
  }
}
