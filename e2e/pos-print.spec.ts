import { mkdirSync, writeFileSync } from "node:fs";
import { deflateSync, inflateSync } from "node:zlib";
import { buildSync } from "esbuild";
import { devices, expect, test } from "@playwright/test";
import type { Browser, BrowserContextOptions, Page } from "@playwright/test";
import type { ReceiptData } from "../src/pos/print/receipt-core";
import { receipt58 } from "../src/pos/print/receipt58";
import { receipt80 } from "../src/pos/print/receipt80";
import { zA4Html, zHtml } from "../src/pos/print/z";
import type { PosInvoice } from "../src/pos/types";
import { hydrated } from "./hydration";
import { pdfStats } from "./pdf-stats";

// POS printing on phones (fix 2026-12-11). The till printed through a hidden iframe; phone browsers print the top page instead of a
// sub-frame, so the cashier got the till screen. print-frame.ts now prints the document in the top page (a shadow root, the document's
// @page in <head>, everything else hidden in print media). The owner's condition: the paper must look exactly as before.
//
// The reference ("before") is the document printed as a document of its own: that is what a desktop browser printed for the frame
// (a frame prints its own document, with its own @page and layout). The "after" is the real app page (/login: the app's CSS, fonts,
// RTL root) with a modal <dialog> open (as the Z dialog is), the document handed to printHtml. Both go through Chrome's print pipeline
// (page.pdf, the document's page size) and through a print-media screenshot; the PDFs must draw the same thing and the pixels must match.
// No database is needed. The PDFs and PNGs are kept under test-results/pos-print for review.
const DIR = process.env.PRINT_OUT_DIR ?? "test-results/pos-print";
const PX_PER_MM = 96 / 25.4;

/** print-frame.ts for the browser (window.__mz.printHtml). */
const helper = buildSync({
  stdin: { contents: `import { printHtml } from "./src/pos/print/print-frame"; (window as any).__mz = { printHtml };`, loader: "ts", resolveDir: process.cwd() },
  bundle: true, write: false, format: "iife", target: "es2020",
}).outputFiles[0].text;

/** A real PNG logo (dark stripes on white), wider than tall, as the settings would store it. */
function pngLogo(w = 240, h = 80): string {
  const crcTable = Array.from({ length: 256 }, (_, n) => { let c = n; for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1; return c >>> 0; });
  const crc = (b: Buffer) => { let c = 0xffffffff; for (const x of b) c = crcTable[(c ^ x) & 0xff] ^ (c >>> 8); return (c ^ 0xffffffff) >>> 0; };
  const chunk = (type: string, data: Buffer) => {
    const len = Buffer.alloc(4); len.writeUInt32BE(data.length);
    const td = Buffer.concat([Buffer.from(type, "latin1"), data]);
    const sum = Buffer.alloc(4); sum.writeUInt32BE(crc(td));
    return Buffer.concat([len, td, sum]);
  };
  const ihdr = Buffer.alloc(13); ihdr.writeUInt32BE(w, 0); ihdr.writeUInt32BE(h, 4); ihdr[8] = 8; ihdr[9] = 2;
  const raw = Buffer.alloc((w * 3 + 1) * h);
  for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) {
    const o = y * (w * 3 + 1) + 1 + x * 3;
    const on = Math.floor(x / 20) % 2 === 0 && y > 10 && y < h - 10;
    raw[o] = on ? 20 : 255; raw[o + 1] = on ? 90 : 255; raw[o + 2] = on ? 160 : 255;
  }
  const png = Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), chunk("IHDR", ihdr), chunk("IDAT", deflateSync(raw)), chunk("IEND", Buffer.alloc(0))]);
  return `data:image/png;base64,${png.toString("base64")}`;
}
const LOGO = pngLogo();

const LABELS: ReceiptData["labels"] = {
  invoice: "فاتورة", date: "التاريخ", cashier: "الكاشير", customer: "العميل", qty: "الكمية", price: "السعر", total: "الإجمالي",
  subtotal: "المجموع", discount: "الخصم", tax: "الضريبة", change: "الباقي", scan: "امسح لعرض الفاتورة", thanks: "شكراً لزيارتكم",
  currency: "ج.س", methods: { cash: "نقداً", bank: "بنكك", credit: "آجل", cash_usd: "نقداً بالدولار" },
};
const line = (unit: string, qty: string, price: string, total: string, discount = "0.00") =>
  ({ item_id: unit, item_unit_id: unit, qty, unit_price: price, discount, tax_id: null, tax_amount: "0.00", line_total: total, weight_from_barcode: false });
const invoice = {
  client_uuid: "0190f000-0000-7000-8000-000000000001", number: "T1-000042", shift_client_uuid: "s", cashier_member_id: "m", customer_id: null,
  client_created_at: "2026-12-11T09:00:00Z", currency: "SDG", discount: "0.00", type: "invoice", share_token: "tok_abcdefghijklmnop",
  lines: [line("u1", "2", "5000.00", "10000.00"), line("u2", "1.250", "3200.00", "3800.00", "200.00"), line("u3", "1", "750.00", "750.00")],
  totals: { subtotal: "14550.00", discount_total: "200.00", tax_total: "0.00", total: "14550.00" },
  payments: [{ method: "cash", amount: "10000.00", currency: "SDG" }, { method: "cash_usd", amount: "3.00", currency: "USD" }],
  change_due: "450.00",
} as unknown as PosInvoice;
const receipt = (logo: string | null): ReceiptData => ({
  invoice, company: "بقالة النيل", branch: { name: "الفرع الرئيسي", address: "الخرطوم، شارع النيل", phone: "0912345678" }, cashier: "أحمد",
  customer: null, names: { u1: "أرز النيل 1 كيلو", u2: "عدس أحمر", u3: "ملح" }, shareUrl: "https://mizan-erp-sd.com/share/tok_abcdefghijklmnop",
  printedAt: "11/12/2026, 11:00", labels: LABELS, lang: "ar", footer: null, logo,
});
const zRows = [
  { term: "عدد الفواتير", value: "21" }, { term: "إجمالي المبيعات", value: "105,000.00" }, { term: "نقداً", value: "90,000.00" },
  { term: "بنكك", value: "15,000.00" }, { term: "النقدية المتوقعة", value: "100,000.00" }, { term: "النقدية المعدودة", value: "99,500.00" },
  { term: "الفرق", value: "-500.00" },
];

const DOCS: { name: string; html: string; widthMm: number }[] = [
  { name: "receipt-58", html: receipt58(receipt(null)), widthMm: 58 },
  { name: "receipt-80", html: receipt80(receipt(null)), widthMm: 80 },
  { name: "receipt-80-logo", html: receipt80(receipt(LOGO)), widthMm: 80 },
  { name: "z-80", html: zHtml("تقرير إقفال الوردية (Z)", zRows, "ar"), widthMm: 80 },
  { name: "z-80-logo", html: zHtml("تقرير إقفال الوردية (Z)", zRows, "ar", LOGO), widthMm: 80 },
  { name: "z-80-en", html: zHtml("Shift close report (Z)", zRows, "en"), widthMm: 80 },
  { name: "z-a4", html: zA4Html("تقرير إقفال الوردية (Z)", "الكاشير 1 · أحمد · 11/12/2026 08:00 – 11/12/2026 16:00", zRows, "ar"), widthMm: 210 },
  { name: "z-a4-logo", html: zA4Html("تقرير إقفال الوردية (Z)", "الكاشير 1 · أحمد", zRows, "ar", LOGO), widthMm: 210 },
];

/** The drawing of every page: the decompressed content streams (text, paths, images), the only part of a PDF that is drawn. */
function drawing(pdf: Buffer): string[] {
  const s = pdf.toString("latin1");
  const out: string[] = [];
  const rx = /stream\r?\n/g;
  let m: RegExpExecArray | null;
  while ((m = rx.exec(s))) {
    const start = m.index + m[0].length;
    const end = s.indexOf("endstream", start);
    try {
      const body = inflateSync(pdf.subarray(start, end)).toString("latin1");
      if (/\b(Tj|TJ|Do|re|f)\b/.test(body) && /\b(cm|Tm|Td)\b/.test(body)) out.push(body);
    } catch { /* fonts and images are not content streams */ }
  }
  return out;
}

/** Where two drawings differ beyond 0.01 pt (a phone's device scale leaves float noise of 1e-7 in an image's matrix); [] = the same. */
function drawingDiff(a: string[], b: string[]): string[] {
  if (a.length !== b.length) return [`pages ${a.length} vs ${b.length}`];
  const out: string[] = [];
  a.forEach((pa, i) => {
    const ta = pa.split(/\s+/), tb = b[i].split(/\s+/);
    if (ta.length !== tb.length) return void out.push(`page ${i}: ${ta.length} vs ${tb.length} tokens`);
    ta.forEach((x, k) => {
      const num = /^-?\d+(\.\d+)?$/;
      const same = x === tb[k] || (num.test(x) && num.test(tb[k]) && Math.abs(Number(x) - Number(tb[k])) <= 0.01);
      if (!same) out.push(`page ${i} token ${k}: ${x} vs ${tb[k]}`);
    });
  });
  return out;
}

/** Pixels that differ between two PNG captures (compared in the page: no image library needed). */
async function pixelDiff(page: Page, a: Buffer, b: Buffer) {
  return page.evaluate(async ([a64, b64]) => {
    const load = async (src: string) => { const i = new Image(); i.src = `data:image/png;base64,${src}`; await i.decode(); return i; };
    const [ia, ib] = await Promise.all([load(a64), load(b64)]);
    if (ia.width !== ib.width || ia.height !== ib.height) return { size: [ia.width, ia.height, ib.width, ib.height], diff: -1, dark: 0 };
    const px = (img: HTMLImageElement) => {
      const c = document.createElement("canvas"); c.width = img.width; c.height = img.height;
      const ctx = c.getContext("2d")!; ctx.drawImage(img, 0, 0);
      return ctx.getImageData(0, 0, c.width, c.height).data;
    };
    const da = px(ia), db = px(ib);
    let diff = 0, dark = 0;
    for (let i = 0; i < da.length; i += 4) {
      if (da[i] !== db[i] || da[i + 1] !== db[i + 1] || da[i + 2] !== db[i + 2]) diff++;
      if (da[i] < 100 && da[i + 1] < 100 && da[i + 2] < 100) dark++;
    }
    return { size: [ia.width, ia.height], diff, dark };
  }, [a.toString("base64"), b.toString("base64")] as const);
}

/** The reference: the document printed on its own (what the frame printed). */
async function before(browser: Browser, html: string, widthMm: number, options?: BrowserContextOptions) {
  const ctx = await browser.newContext(options ?? { viewport: { width: Math.round(widthMm * PX_PER_MM), height: 600 } });
  const page = await ctx.newPage();
  await page.setContent(html, { waitUntil: "load" });
  const pdf = await page.pdf({ preferCSSPageSize: true });
  await page.emulateMedia({ media: "print" });
  const png = await page.screenshot({ fullPage: true });
  await ctx.close();
  return { pdf, png };
}

/** Opens a page of the app with the helper loaded and print() recorded (no dialog; no afterprint, as on a phone). */
async function appPage(browser: Browser, options: BrowserContextOptions) {
  const ctx = await browser.newContext(options);
  // print-frame.ts keeps the printed document in a CLOSED shadow root (tools that walk open roots must not find a second <body>);
  // the test keeps its own handle on that root to read what was printed
  await ctx.addInitScript(() => {
    const attach = Element.prototype.attachShadow;
    Element.prototype.attachShadow = function (this: Element, init: ShadowRootInit) {
      const root = attach.call(this, init);
      if (this.localName === "mizan-print") Object.defineProperty(this, "__printRoot", { value: root });
      return root;
    };
  });
  const page = await ctx.newPage();
  await page.goto("/login");
  // hydrated and settled: React must not move the focus or the title under the test
  await page.waitForLoadState("networkidle");
  await hydrated(page.getByRole("button").last());
  await page.addScriptTag({ content: helper });
  await page.evaluate(() => {
    const w = window as Window & { __printCalls?: number };
    w.__printCalls = 0;
    window.print = () => { w.__printCalls = (w.__printCalls ?? 0) + 1; };
  });
  return { ctx, page };
}

/** Hands `html` to printHtml with a modal dialog open (the Z dialog's case) and focus in an input; the print root stays installed. */
async function handOver(page: Page, html: string) {
  await page.evaluate(async (doc) => {
    const d = document.createElement("dialog");
    d.innerHTML = `<p>نافذة مفتوحة على الشاشة</p><input aria-label="in-dialog">`;
    document.body.appendChild(d);
    d.showModal();
    (d.querySelector("input") as HTMLInputElement).focus();
    await (window as unknown as { __mz: { printHtml: (h: string) => Promise<void> } }).__mz.printHtml(doc);
  }, html);
  expect(await page.evaluate(() => (window as Window & { __printCalls?: number }).__printCalls)).toBe(1);
}

/** Text visible in the current media outside the print root, and the print root's own box. */
const visibility = (page: Page) =>
  page.evaluate(() => {
    const outside: string[] = [];
    const walk = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    while (walk.nextNode()) {
      const el = walk.currentNode.parentElement;
      const text = walk.currentNode.textContent?.trim();
      if (!text || !el || el.closest("mizan-print")) continue;
      if (el.checkVisibility({ visibilityProperty: true, opacityProperty: false })) outside.push(text);
    }
    const controls = [...document.querySelectorAll("input, button, dialog")].filter((e) => !e.closest("mizan-print") && e.checkVisibility()).length;
    const host = document.querySelector("mizan-print");
    const r = host?.getBoundingClientRect();
    const inner = (host as (Element & { __printRoot?: ShadowRoot }) | null)?.__printRoot?.querySelector("body")?.textContent ?? "";
    // Playwright's own view of the page: one <body>, and the receipt's text nowhere (the root is closed)
    const open = host?.shadowRoot ?? null;
    return { outside, controls, host: r ? { w: r.width, h: r.height } : null, inner, open: open !== null };
  });

test.describe("POS printing in the top page (phones print the top page, not a frame)", () => {
  mkdirSync(DIR, { recursive: true });

  for (const d of DOCS) {
    test(`${d.name}: the printed output is the same as the document printed on its own`, async ({ browser }) => {
      const ref = await before(browser, d.html, d.widthMm);
      const { ctx, page } = await appPage(browser, { viewport: { width: Math.round(d.widthMm * PX_PER_MM), height: 600 } });
      await handOver(page, d.html);
      const pdf = await page.pdf({ preferCSSPageSize: true });
      await page.emulateMedia({ media: "print" });
      const v = await visibility(page);
      const png = await page.screenshot({ fullPage: true });
      writeFileSync(`${DIR}/${d.name}-before.pdf`, ref.pdf);
      writeFileSync(`${DIR}/${d.name}-after.pdf`, pdf);
      writeFileSync(`${DIR}/${d.name}-before.png`, ref.png);
      writeFileSync(`${DIR}/${d.name}-after.png`, png);

      // in print media only the document shows: no text, field, button or dialog of the page
      expect(v.outside).toEqual([]);
      expect(v.controls).toBe(0);
      expect(v.host!.h).toBeGreaterThan(50);

      // Chrome's print pipeline: the same pages (count, size) drawing the same thing
      const [a, b] = [pdfStats(ref.pdf), pdfStats(pdf)];
      expect(b.pages).toBe(a.pages);
      expect(b.sizes).toEqual(a.sizes);
      expect(b.text).toBe(a.text);
      expect(b.fills).toBe(a.fills);
      expect(drawing(pdf)).toEqual(drawing(ref.pdf));
      expect(/\/Subtype\s*\/Image/.test(pdf.toString("latin1"))).toBe(d.name.endsWith("-logo"));

      // the print-media rendering, pixel for pixel
      const px = await pixelDiff(page, ref.png, png);
      test.info().annotations.push({ type: "pixels", description: `${d.name}: ${JSON.stringify(px)} pdf ${JSON.stringify(b)}` });
      expect(px.diff).toBe(0);
      expect(px.dark).toBeGreaterThan(500);
      await ctx.close();
    });
  }

  test("the page is restored after printing: afterprint of a blocking dialog, or the next touch / key on a phone", async ({ browser }) => {
    const { ctx, page } = await appPage(browser, { viewport: { width: 1000, height: 700 } });
    const titleBefore = await page.title();
    const css = () => page.evaluate(() => ({ host: document.querySelectorAll("mizan-print").length, style: document.querySelectorAll("#mizan-print-style").length, title: document.title }));
    // the scan field stand-in (outside React, so hydration cannot replace it)
    await page.evaluate(() => { const i = document.createElement("input"); i.setAttribute("aria-label", "scan"); document.body.appendChild(i); });
    const field = page.getByLabel("scan", { exact: true });
    await field.focus();
    // a desktop dialog: print() blocks and afterprint fires before it returns
    await page.evaluate(() => { window.print = () => { window.dispatchEvent(new Event("afterprint")); }; });
    await page.evaluate((doc) => (window as unknown as { __mz: { printHtml: (h: string) => Promise<void> } }).__mz.printHtml(doc), DOCS[1].html);
    expect(await css()).toEqual({ host: 0, style: 0, title: titleBefore });
    await expect(field).toBeFocused();
    // a phone: print() returns at once; the root waits (invisible on screen, the page usable) and goes at the next key
    await page.evaluate(() => { window.print = () => {}; });
    await page.evaluate((doc) => (window as unknown as { __mz: { printHtml: (h: string) => Promise<void> } }).__mz.printHtml(doc), DOCS[3].html);
    expect(await css()).toEqual({ host: 1, style: 1, title: "تقرير إقفال الوردية (Z)" });
    await expect(field).toBeFocused();
    await expect(page.locator("mizan-print")).toBeHidden();
    await expect(field).toBeVisible();
    await page.keyboard.press("Shift");
    expect(await css()).toEqual({ host: 0, style: 0, title: titleBefore });
    await ctx.close();
  });

  for (const name of ["Pixel 7", "iPhone 14"] as const) {
    test(`on a phone (${name} emulated in Chromium) print media shows only the receipt`, async ({ browser }) => {
      // the device's screen, user agent, scale, touch and mobile viewport (its browser type stays this project's Chromium)
      const { viewport, userAgent, deviceScaleFactor, isMobile, hasTouch } = devices[name];
      const device = { viewport, userAgent, deviceScaleFactor, isMobile, hasTouch };
      const { ctx, page } = await appPage(browser, device);
      const screenText = await page.locator("body").innerText();
      await handOver(page, DOCS[2].html);
      await page.emulateMedia({ media: "print" });
      const v = await visibility(page);
      expect(v.outside).toEqual([]);
      expect(v.controls).toBe(0);
      expect(v.host!.h).toBeGreaterThan(200);
      expect(v.inner).toContain("T1-000042");
      // the receipt waiting in the page is invisible to locators: one <body>, its text in no element (CI round 1: a second <body> broke strict mode)
      expect(v.open).toBe(false);
      await expect(page.locator("body")).toHaveCount(1);
      // the only match is the page's <title>: it carries the document's title while the print waits (a phone names the PDF after it)
      expect(await page.getByText("T1-000042").evaluateAll((els) => els.map((e) => e.localName))).toEqual(["title"]);
      expect(screenText).not.toContain("T1-000042");
      const pdf = await page.pdf({ preferCSSPageSize: true });
      writeFileSync(`${DIR}/phone-${name.replace(/\s/g, "-")}.pdf`, pdf);
      // the same drawing as the document printed on its own in the same (phone) browser
      expect(drawingDiff(drawing(pdf), drawing((await before(browser, DOCS[2].html, 80, device)).pdf))).toEqual([]);
      // back on screen the page is untouched and the receipt is not shown
      await page.emulateMedia({ media: "screen" });
      await expect(page.locator("mizan-print")).toBeHidden();
      await ctx.close();
    });
  }
});

// ---------------------------------------------------------------------------------------------------------------- the paper (owner, 2026-12-11)
// `size: 58mm auto` / `80mm auto` was invalid CSS (auto only stands alone): Chrome dropped the size and printed on Letter, the 58/80 mm column at
// one edge of an 8.5 in sheet. The paper is now 58 x 297 mm / 80 x 297 mm (a length alone would be a square). The receipt's look is unchanged:
// its body was already fixed in mm with border-box and no margin, so only the sheet changes. The 80 mm Z also gets box-sizing: border-box (its
// body was 80 mm + 2 x 3 mm padding = 86 mm, 6 mm off a real 80 mm sheet): its content is 6 mm narrower, by design.
const PT_PER_MM = 72 / 25.4;
/** The document as main printed it: the old @page (and, for the Z, the old content-box body). */
function previous(html: string): string {
  const old = html.replace(/@page \{ size: (58|80)mm 297mm; margin: 0; \}/, "@page { size: $1mm auto; margin: 0; }").replace("body { box-sizing: border-box; margin: 0; padding: 3mm; width: 80mm;", "body { margin: 0; padding: 3mm; width: 80mm;");
  expect(old).not.toBe(html);
  return old;
}

/** The text of every page as drawn: glyph runs, fonts and their relative moves in order, and each run's absolute origin (Tm) apart. */
function textOf(pdf: Buffer) {
  return drawing(pdf).map((stream) => {
    const ops: string[] = [];
    const origins: { x: number; y: number; size: number }[] = [];
    let size = 0;
    const rx = /(-?[\d.]+) (-?[\d.]+) (-?[\d.]+) (-?[\d.]+) (-?[\d.]+) (-?[\d.]+) Tm|\/\w+ ([\d.]+) Tf|-?[\d.]+ -?[\d.]+ Td|(?:<[0-9A-Fa-f]*>|\((?:\\.|[^\\)])*\)) Tj|\[[^\]]*\] TJ|ActualText ?(?:<[0-9A-Fa-f]+>|\([^)]*\))/g;
    let m: RegExpExecArray | null;
    while ((m = rx.exec(stream))) {
      if (m[1] !== undefined) { ops.push("Tm"); origins.push({ x: Number(m[5]), y: Number(m[6]), size }); continue; }
      if (m[7] !== undefined) size = Number(m[7]);
      ops.push(m[0]);
    }
    return { ops, origins };
  });
}
const glyphRuns = (pdf: Buffer) => textOf(pdf).reduce((n, p) => n + p.ops.filter((o) => /T[jJ]$/.test(o)).length, 0);

test.describe("the receipt paper: 58 / 80 x 297 mm, the receipt unchanged", () => {
  mkdirSync(DIR, { recursive: true });
  const sheet = (mm: number) => [mm * PT_PER_MM, 297 * PT_PER_MM];

  for (const d of DOCS.filter((x) => x.widthMm !== 210)) {
    const isZ = d.name.startsWith("z-");
    test(`${d.name}: printed on ${d.widthMm} x 297 mm; ${isZ ? "the same text (the body is now border-box)" : "the same drawing and pixels as before, only the sheet changed"}`, async ({ browser }) => {
      const now = await before(browser, d.html, d.widthMm);
      const was = await before(browser, previous(d.html), d.widthMm);
      writeFileSync(`${DIR}/paper-${d.name}-was.pdf`, was.pdf);
      writeFileSync(`${DIR}/paper-${d.name}-now.pdf`, now.pdf);
      const [a, b] = [pdfStats(was.pdf), pdfStats(now.pdf)];
      test.info().annotations.push({ type: "paper", description: `${d.name}: was ${JSON.stringify(a.sizes)} now ${JSON.stringify(b.sizes)} (${b.sizes.map(([w, h]) => `${(w / PT_PER_MM).toFixed(2)} x ${(h / PT_PER_MM).toFixed(2)} mm`).join(", ")})` });
      expect(a.sizes).toEqual([[612, 792]]); // before: Chrome's default (Letter), the size having been dropped
      expect(b.pages).toBe(1);
      const [w, h] = b.sizes[0];
      expect(Math.abs(w - sheet(d.widthMm)[0])).toBeLessThan(1); // Chrome rounds the sheet to whole CSS pixels (< 0.3 mm)
      expect(Math.abs(h - sheet(d.widthMm)[1])).toBeLessThan(1);
      expect(b.text).toBe(a.text);
      expect(b.fills).toBe(a.fills);
      const [ta, tb] = [textOf(was.pdf), textOf(now.pdf)];
      expect(tb.map((p) => p.ops)).toEqual(ta.map((p) => p.ops));
      if (!isZ) {
        // every run moved by one and the same offset: the column is where it was on the old sheet, relative to itself
        const dx = tb[0].origins[0].x - ta[0].origins[0].x;
        const dy = tb[0].origins[0].y - ta[0].origins[0].y;
        tb[0].origins.forEach((o, i) => {
          expect(Math.abs(o.x - ta[0].origins[i].x - dx)).toBeLessThan(0.01);
          expect(Math.abs(o.y - ta[0].origins[i].y - dy)).toBeLessThan(0.01);
        });
        // and the receipt renders pixel for pixel as before
        const { ctx, page } = await appPage(browser, { viewport: { width: 400, height: 300 } });
        const px = await pixelDiff(page, was.png, now.png);
        expect(px.diff).toBe(0);
        await ctx.close();
      }
    });
  }

  test("a receipt longer than 297 mm continues on the next sheet between lines: no line is cut", async ({ browser }) => {
    const many = { ...receipt(LOGO), invoice: { ...invoice, lines: Array.from({ length: 70 }, (_, i) => line(`u${i % 3 + 1}`, String(i + 1), "1000.00", `${(i + 1) * 1000}.00`)) } };
    const html = receipt80(many);
    const now = await before(browser, html, 80);
    writeFileSync(`${DIR}/paper-receipt-80-long.pdf`, now.pdf);
    const s = pdfStats(now.pdf);
    test.info().annotations.push({ type: "paper", description: `receipt-80-long: ${s.pages} sheets ${JSON.stringify(s.sizes)}` });
    expect(s.pages).toBeGreaterThan(1);
    for (const [w, h] of s.sizes) {
      expect(Math.abs(w - sheet(80)[0])).toBeLessThan(1);
      expect(Math.abs(h - sheet(80)[1])).toBeLessThan(1);
    }
    // a line cut by the sheet edge would be drawn on both sheets: the runs are exactly those of the same receipt on one tall sheet
    const tall = await before(browser, html.replace("size: 80mm 297mm", "size: 80mm 3000mm"), 80);
    expect(pdfStats(tall.pdf).pages).toBe(1);
    expect(glyphRuns(now.pdf)).toBe(glyphRuns(tall.pdf));
    // and every run of the page body lies wholly inside its sheet. A page's content stream is drawn in CSS px through
    // "0.24 0 0 -0.24 0 H cm" then "3.125 0 0 3.125 tx ty cm" (ty = minus the sheets above); a run's top and baseline must fall between
    // 0 and the sheet's height in those units. (Streams drawn in another space, an image's, are left to the count above.)
    let checked = 0;
    drawing(now.pdf).forEach((stream, i) => {
      const outer = /^\s*([\d.]+) 0 0 -([\d.]+) 0 ([\d.]+) cm/.exec(stream);
      const inner = /\bq\s+(?:[^q]*?W\* n\s+q\s+)?([\d.]+) 0 0 ([\d.]+) (-?[\d.]+) (-?[\d.]+) cm/.exec(stream);
      if (!outer || !inner || Math.abs(Number(inner[1]) * Number(outer[1]) - 0.75) > 0.001) return;
      const sheetH = Number(outer[3]) / Number(outer[1]);
      for (const o of textOf(now.pdf)[i].origins) {
        const y = Number(inner[1]) * o.y + Number(inner[4]);
        expect(y - Number(inner[1]) * o.size).toBeGreaterThanOrEqual(0);
        expect(y).toBeLessThanOrEqual(sheetH);
        checked++;
      }
    });
    expect(checked).toBeGreaterThan(300);
  });
});
