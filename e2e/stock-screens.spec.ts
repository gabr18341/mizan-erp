import { mkdirSync } from "node:fs";
import { expect, test } from "@playwright/test";
import type { Locator, Page } from "@playwright/test";

// T003 Task 9b screenshots for review: the stock document screens from their /design previews (real components, fabricated data).
// Written to STOCK_SHOTS_DIR when set (the review folder), else to Playwright's output dir; never committed.
const DIR = process.env.STOCK_SHOTS_DIR ?? "test-results/screens-stock";
const SIZES = { desktop: { width: 1280, height: 800 }, mobile: { width: 390, height: 844 } } as const;
const P = "/design/inventory/stock";

type Prepare = (p: Page) => Promise<void>;
const OPENING_CSV = "\ufeffرمز المخزن,رمز الصنف,الوحدة,الكمية,تكلفة الوحدة\r\nMAIN,SUG1,كرتونة,10,26500\r\nMAIN,RICE5,حبة,\"1,5\",8200\r\nKH,OIL2,حبة,24,5400\r\n";
const SCREENS: [string, string, (p: Page) => Locator, Prepare?][] = [
  ["01-transfers-list", `${P}/transfers`, (p) => p.getByTestId("transfer-TRF-MAIN-14")],
  ["02-transfer-new", `${P}/transfer-new`, (p) => p.getByRole("button", { name: "احفظ المسودة" })],
  ["03-transfer-new-errors", `${P}/transfer-new?error=1`, (p) => p.getByText("اختر التشغيلة لهذا الصنف")],
  ["04-transfer-draft", `${P}/transfer-draft`, (p) => p.getByRole("button", { name: "أرسل التحويل" })],
  ["05-transfer-receive", `${P}/transfer-receive`, (p) => p.getByRole("button", { name: "استلم التحويل" })],
  ["06-transfer-receive-shortage", `${P}/transfer-receive?short=1`, (p) => p.getByText("اكتب الكمية المستلمة (صفر إن لم يصل شيء)")],
  ["07-transfer-shortage-approval", `${P}/transfer-receive?short=approval`, (p) => p.getByRole("dialog").getByLabel("رمز PIN للمعتمِد")],
  ["08-transfer-received", `${P}/transfer-received`, (p) => p.getByText("وافق على النقص")],
  ["09-counts-list", `${P}/counts`, (p) => p.getByText("CNT-KH-000007")],
  ["10-count-new", `${P}/count-new`, (p) => p.getByRole("button", { name: "ابدأ الجرد" })],
  ["11-count-new-in-open-count", `${P}/count-new?error=1`, (p) => p.getByText("في النطاق صنف على جرد آخر مفتوح").first()],
  ["12-count-sheet", `${P}/count-sheet`, (p) => p.getByTestId("count-progress")],
  ["13-count-sheet-error", `${P}/count-sheet?error=1`, (p) => p.getByText("بلا فاصلة").first()],
  ["14-count-review", `${P}/count-review`, (p) => p.getByRole("button", { name: "اعتمد الجرد" })],
  ["15-count-posted", `${P}/count-posted`, (p) => p.getByRole("columnheader", { name: "الفرق" })],
  ["16-write-offs-list", `${P}/write-offs`, (p) => p.getByText("ADR-MAIN-2")],
  ["17-write-off-new", `${P}/write-off-new`, (p) => p.getByRole("button", { name: "احفظ المسودة" })],
  ["18-write-off-draft-owner", `${P}/write-off-draft`, (p) => p.getByRole("button", { name: "نفّذ الإتلاف" })],
  ["19-write-off-approval", `${P}/write-off-draft?as=store&approval=1`, (p) => p.getByRole("dialog").getByLabel("رمز PIN للمعتمِد")],
  ["20-write-off-version-changed", `${P}/write-off-draft?stale=1`, (p) => p.getByText("تغيّرت المسودة بعد أن فتحتها")],
  ["21-write-off-posted", `${P}/write-off-posted`, (p) => p.getByRole("button", { name: "اعكس الإتلاف" })],
  ["22-write-off-replayed", `${P}/write-off-posted?replayed=1`, (p) => p.getByText("التنبيهات غير متاحة لهذه المرة")],
  ["23-write-off-reversed", `${P}/write-off-reversed`, (p) => p.getByRole("link", { name: "مستند العكس ADR-MAIN-2" })],
  ["24-reversal-document", `${P}/reversal`, (p) => p.getByRole("link", { name: "عكس للمستند ADJ-MAIN-8" })],
  ["25-opening-entry", `${P}/opening`, (p) => p.getByRole("button", { name: "افحص السطور" })],
  ["26-opening-errors", `${P}/opening?state=errors`, (p) => p.getByText("في سطرين خطأ").first()],
  ["27-opening-applied", `${P}/opening?state=applied`, (p) => p.getByText("طُبّق المخزون الافتتاحي")],
  ["28-opening-document", `${P}/opening-doc`, (p) => p.getByRole("button", { name: "تراجع عن هذا المخزون الافتتاحي" })],
  ["29-opening-undo-refused", `${P}/opening-doc?undo=1&refused=1`, (p) => p.getByRole("dialog").getByText("لا يمكن التراجع")],
  ["30-opening-restricted", `${P}/opening-restricted`, (p) => p.getByRole("note")],
  ["31-limited-member-new-transfer", `${P}/transfer-new?as=store`, (p) => p.getByText("التحويل إلى فرع آخر يحتاج من يعمل على الفرعين")],
  ["32-transfer-draft-unsaved", `${P}/transfer-draft`, (p) => p.getByText("احفظ التعديلات أولاً").first(),
    async (p) => { await p.getByLabel(/^الكمية — سكر الأمل/).fill("5"); }],
  ["33-count-submit-blocked", `${P}/count-sheet?error=1`, (p) => p.getByText(/صحّح الأرقام المرفوضة/),
    async (p) => { await p.getByRole("button", { name: "أرسل للمراجعة" }).click(); }],
  ["34-opening-import-bad-row", `${P}/opening`, (p) => p.getByText(/السطر 3 في الملف/).first(),
    async (p) => {
      await expect(p.getByLabel("ملف المخزون الافتتاحي")).toBeEnabled();
      await p.getByLabel("ملف المخزون الافتتاحي").setInputFiles({ name: "opening.csv", mimeType: "text/csv", buffer: Buffer.from(OPENING_CSV) });
      await p.getByRole("button", { name: "افحص السطور" }).click();
    }],
  ["36-transfers-list-capped", `${P}/transfers?many=1`, (p) => p.getByText("تظهر آخر 100 مستند فقط")],
  ["35-report-filter-branch", "/design/report-branch?branch=22222222-2222-4222-8222-222222222222", (p) => p.locator("#rf-branch")],
];

for (const [size, viewport] of Object.entries(SIZES)) {
  for (const [name, path, ready, prepare] of SCREENS) {
    test(`stock screenshot ${name} ${size}`, async ({ page }) => {
      mkdirSync(DIR, { recursive: true });
      await page.setViewportSize(viewport);
      await page.goto(path);
      if (prepare) await prepare(page);
      await expect(ready(page)).toBeVisible();
      if (name === "35-report-filter-branch") await expect(page.locator("#rf-branch")).toHaveValue("22222222-2222-4222-8222-222222222222");
      await page.evaluate(() => document.fonts.ready);
      const dialog = (await page.getByRole("dialog").count()) > 0;
      if (!dialog) {
        await page.addStyleTag({ content: '.mz-sticky-bar { position: static !important; } nav[aria-label="التنقل السفلي"] { display: none !important; }' });
      }
      // nothing overflows the phone's width (RTL tables become cards)
      // an editable table fits its card at desktop width too (I-8): nothing hidden behind a sideways scroll
      if (size === "desktop") {
        const clipped = await page.evaluate(() => [...document.querySelectorAll(".mz-table--edit")].map((t) => t.parentElement!.scrollWidth - t.parentElement!.clientWidth).filter((d) => d > 1));
        expect(clipped).toEqual([]);
        // and no box in an editable table is squeezed by its neighbours: each keeps room for «1500.5», the example our own number hint gives
        // (the native date input behind the picker button is excluded: it is a helper, not a box the user types in)
        const thin = await page.evaluate(() => {
          const ctx = document.createElement("canvas").getContext("2d")!;
          return [...document.querySelectorAll<HTMLInputElement | HTMLSelectElement>(".mz-table--edit input:not([type=checkbox]):not([type=file]):not([type=date]), .mz-table--edit select")]
            .filter((e) => e.offsetParent !== null).flatMap((e) => {
              const cs = getComputedStyle(e);
              ctx.font = `${cs.fontWeight} ${cs.fontSize} ${cs.fontFamily}`;
              const room = e.clientWidth - parseFloat(cs.paddingLeft) - parseFloat(cs.paddingRight) - (e.tagName === "SELECT" ? 24 : 0);
              return ctx.measureText("1500.5").width > room ? [`${e.labels?.[0]?.textContent ?? e.getAttribute("aria-label")} ${e.clientWidth}`] : [];
            });
        });
        expect(thin).toEqual([]);
      }
      // at both widths (T003 9b fix round 1): the chosen option of a select in an editable table is readable whole (no «سبب الم»), measured in the select's own font
      const cut = await page.evaluate(() => {
        const ctx = document.createElement("canvas").getContext("2d")!;
        return [...document.querySelectorAll<HTMLSelectElement | HTMLInputElement>(".mz-table--edit select, .mz-table--edit input[placeholder]")].filter((e) => e.offsetParent !== null).flatMap((s) => {
          const cs = getComputedStyle(s);
          ctx.font = `${cs.fontWeight} ${cs.fontSize} ${cs.fontFamily}`;
          const isSelect = s instanceof HTMLSelectElement;
          // a select shows its chosen option; an empty box shows its placeholder («يوم/شهر/سنة» must not lose its first word)
          const text = isSelect ? (s.selectedOptions[0]?.text ?? "") : (s.value ? "" : s.placeholder);
          // the native arrow (appearance: auto) sits inside the box but outside the padding: keep 24px for it
          const room = s.clientWidth - parseFloat(cs.paddingLeft) - parseFloat(cs.paddingRight) - (isSelect ? 24 : 0);
          return ctx.measureText(text).width > room ? [text] : [];
        });
      });
      expect(cut).toEqual([]);
      if (size === "mobile" && !dialog) {
        const wide = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
        expect(wide).toBeLessThanOrEqual(1);
      }
      await page.screenshot({ path: `${DIR}/${name}-${size}.png`, fullPage: !dialog });
    });
  }
}
