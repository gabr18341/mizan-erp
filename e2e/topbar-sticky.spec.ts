import { expect, test } from "@playwright/test";
import type { Locator, Page } from "@playwright/test";
import { clickHydrated, hydrated } from "./hydration";

// fix/topbar-sticky: from 1024px the bar with the company, branch, dollar rate and alerts bell stays in view while the page scrolls, and nothing
// that is scrolled to ends under it. The phone, whose own bar was always sticky, is unchanged. Design previews: no database.
const PREVIEW = "/design/inventory/item-form";
const SHOTS = process.env.SHOTS_DIR;
const LANGS = [
  { locale: "ar", bar: "الشركة والفرع", company: "الشركة", branch: "الفرع", bell: /^التنبيهات/ },
  { locale: "en", bar: "Company and branch", company: "Company", branch: "Branch", bell: /^Alerts/ },
] as const;

const scrollY = (page: Page) => page.evaluate(() => Math.round(window.scrollY));
const topOf = (l: Locator) => l.evaluate((e) => e.getBoundingClientRect().top);
/** the element is what a press in its middle would reach: nothing lies over it */
const uncovered = (l: Locator) => l.evaluate((e) => {
  const r = e.getBoundingClientRect();
  const hit = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2);
  return !!hit && (e === hit || e.contains(hit) || hit.contains(e));
});

async function open(page: Page, locale: string, width: number, height = 700) {
  await page.context().addCookies([{ name: "mizan_locale", value: locale, url: new URL(test.info().project.use.baseURL!).origin }]);
  await page.setViewportSize({ width, height });
  await page.goto(PREVIEW);
  await hydrated(page.locator("main form button[type=submit]").first());
}

for (const l of LANGS) {
  test.describe(`the top bar while the page scrolls (${l.locale})`, () => {
    test("at 1280 the company, branch, rate and bell stay in view, and the page's own sticky bar is not covered", async ({ page }) => {
      await open(page, l.locale, 1280);
      const bar = page.getByRole("banner", { name: l.bar });
      const controls = [
        bar.getByRole("combobox", { name: l.company, exact: true }), bar.getByRole("combobox", { name: l.branch, exact: true }),
        bar.locator(".mz-rate__btn"), bar.getByRole("button", { name: l.bell }),
      ];
      await page.evaluate(() => window.scrollTo(0, 900));
      expect(await scrollY(page)).toBeGreaterThan(600);
      for (const c of controls) {
        await expect(c).toBeInViewport({ ratio: 1 });
        expect(await uncovered(c)).toBe(true);
      }
      expect(await topOf(bar)).toBe(0);
      if (SHOTS) await page.screenshot({ path: `${SHOTS}/1280-scrolled-${l.locale}.png` });
      const sticky = page.locator("main .mz-sticky-bar");
      await expect(sticky).toBeInViewport({ ratio: 1 });
      expect(await uncovered(sticky.locator("button[type=submit]"))).toBe(true);
      // the side menu stands beside it, from the top of the window
      expect(await topOf(page.locator(".mz-sidebar"))).toBe(0);
      // the focus going to what is already fixed in view does not move the page
      const y = await scrollY(page);
      for (const c of [...controls, page.getByTestId("menu-fold")]) {
        await c.focus();
        await page.waitForTimeout(50);
        expect(await scrollY(page)).toBe(y);
      }
    });

    test("at 1280 a field scrolled to, focused or refused ends below the bar", async ({ page }) => {
      await open(page, l.locale, 1280);
      const bar = page.getByRole("banner", { name: l.bar });
      const barEnd = () => bar.evaluate((e) => e.getBoundingClientRect().bottom);
      const field = page.locator("main form input:not([type=hidden])").first();
      // left behind the bar, then focused: the keyboard's way (Shift+Tab, a script's focus())
      const under = () => field.evaluate((e) => window.scrollBy(0, e.getBoundingClientRect().top - 10));
      await under();
      await field.focus();
      await expect.poll(() => topOf(field)).toBeGreaterThanOrEqual(await barEnd());
      await field.blur();
      // an anchor, and scrollIntoView to the start
      await page.evaluate(() => window.scrollTo(0, 900));
      await field.evaluate((e) => e.scrollIntoView({ block: "start" }));
      expect(await topOf(field)).toBeGreaterThanOrEqual(await barEnd());
      // refused on save from the foot of the page (Form's move to the field, PR #72)
      await field.fill("");
      await page.evaluate(() => window.scrollTo(0, document.documentElement.scrollHeight));
      await clickHydrated(page.locator("main .mz-sticky-bar button[type=submit]"));
      await expect(field).toBeFocused();
      await expect.poll(() => topOf(field)).toBeGreaterThanOrEqual(await barEnd());
      await expect(field).toBeInViewport({ ratio: 1 });
      await expect.poll(() => uncovered(field)).toBe(true);
    });

    test("at 1280 on a short window, going back up the side menu moves the menu and not the page", async ({ page }) => {
      await open(page, l.locale, 1280, 420);
      const side = page.locator(".mz-sidebar");
      const links = side.locator(".mz-menu__link, .mz-sidebar__brand, .mz-sidebar__fold");
      await page.evaluate(() => window.scrollTo(0, 900));
      await side.evaluate((e) => { e.scrollTop = e.scrollHeight; });
      for (let i = (await links.count()) - 1; i >= 0; i--) {
        const link = links.nth(i);
        await link.focus();
        await expect(link).toBeInViewport({ ratio: 0.99 });
        expect(await scrollY(page)).toBe(900);
      }
    });

    test("at 390 nothing changed: no top bar, the phone's own bar stays, and no room is kept at the top of a scroll", async ({ page }) => {
      await open(page, l.locale, 390, 780);
      await expect(page.locator(".mz-topbar")).toBeHidden();
      await page.evaluate(() => window.scrollTo(0, 900));
      expect(await topOf(page.locator(".mz-mobilebar"))).toBe(0);
      expect(await page.evaluate(() => getComputedStyle(document.documentElement).scrollPaddingTop)).toBe("auto");
      expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(true);
      if (SHOTS) await page.screenshot({ path: `${SHOTS}/390-scrolled-${l.locale}.png` });
    });
  });
}

test("print leaves the bar out and keeps no room for it", async ({ page }) => {
  await open(page, "ar", 1280);
  await page.emulateMedia({ media: "print" });
  await expect(page.locator(".mz-topbar")).toBeHidden();
  expect(await page.evaluate(() => getComputedStyle(document.documentElement).scrollPaddingTop)).toBe("auto");
});

// the preview draws the placeholder inside a page of the shell, so each bar is measured against its own column
test("the shell's placeholder holds the bar's place as the loaded shell does: at the top of its column, the same height, sticky", async ({ page }) => {
  await page.setViewportSize({ width: 1280, height: 700 });
  for (const [path, shell] of [["/design/owner-dashboard?loading=shell", '.mz-app[aria-busy="true"]'], ["/design/owner-dashboard", ".mz-app:not([aria-busy])"]]) {
    await page.goto(path!);
    const bar = page.locator(`${shell} .mz-topbar:visible`);
    await expect(bar).toHaveCSS("position", "sticky");
    expect(await bar.evaluate((e) => {
      const r = e.getBoundingClientRect(), column = e.parentElement!.getBoundingClientRect();
      return { top: r.top - column.top, side: r.width - column.width, height: r.height };
    }), path).toEqual({ top: 0, side: 0, height: 64 });
  }
});
