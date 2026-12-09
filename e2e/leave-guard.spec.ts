import { expect, test } from "@playwright/test";
import { hydrated } from "./hydration";

// Written for CI, not run where it was authored (no browser stack there). From the /design previews: real components, fabricated data.
const P = "/design/inventory/stock";

test.describe("an edited, unsaved stock draft warns before it is left (I3)", () => {
  test("a link asks first; staying keeps the page and the edit; leaving goes where the link went", async ({ page }) => {
    await page.goto(`${P}/transfer-draft`);
    const field = page.getByLabel("تاريخ الإرسال", { exact: true });
    await hydrated(field);
    // an unedited draft is left without a question
    await page.evaluate(() => {
      const a = document.createElement("a");
      a.href = "/design/inventory/stock/transfer-new";
      a.id = "probe-link";
      a.textContent = "probe";
      document.body.append(a);
    });
    await field.fill("26/11/2026");
    await expect(field).toHaveValue("26/11/2026");
    await page.locator("#probe-link").click();
    const dialog = page.getByRole("dialog", { name: "هل تغادر دون حفظ؟" });
    await expect(dialog).toBeVisible();
    await expect(page).toHaveURL(/transfer-draft/);
    await dialog.getByRole("button", { name: "ابقَ في الصفحة" }).last().click();
    await expect(dialog).toBeHidden();
    await expect(page).toHaveURL(/transfer-draft/);
    await expect(field).toHaveValue("26/11/2026");
    await page.locator("#probe-link").click();
    await dialog.getByRole("button", { name: "غادر دون حفظ" }).click();
    await expect(page).toHaveURL(/transfer-new/);
  });

  test("the tab warns on reload while the draft has edits, and not when it has none", async ({ page }) => {
    await page.goto(`${P}/transfer-draft`);
    const field = page.getByLabel("تاريخ الإرسال", { exact: true });
    await hydrated(field);
    const prevented = () => page.evaluate(() => {
      const e = new Event("beforeunload", { cancelable: true });
      window.dispatchEvent(e);
      return e.defaultPrevented;
    });
    expect(await prevented()).toBe(false);
    await field.fill("26/11/2026");
    await expect(field).toHaveValue("26/11/2026");
    expect(await prevented()).toBe(true);
  });
});

test.describe("the date field's invisible native input lies over the calendar button in Arabic (I2)", () => {
  test("at the button's centre the native date input is hit; at the text box's right end the text box is", async ({ page }) => {
    await page.goto(`${P}/transfer-new`);
    const field = page.getByLabel("تاريخ الإرسال", { exact: true });
    await hydrated(field);
    const hit = await page.evaluate(() => {
      const text = document.querySelector<HTMLInputElement>(".mz-date__row > input[type=text]")!;
      const button = document.querySelector<HTMLElement>(".mz-date__pick")!;
      const at = (r: DOMRect, x: number) => document.elementFromPoint(x, r.top + r.height / 2);
      const b = button.getBoundingClientRect();
      const t = text.getBoundingClientRect();
      return {
        dir: getComputedStyle(document.documentElement).direction,
        overButton: at(b, b.left + b.width / 2)?.getAttribute("type"),
        rightEndOfText: at(t, t.right - 4) === text,
      };
    });
    expect(hit.dir).toBe("rtl");
    expect(hit.overButton).toBe("date");
    expect(hit.rightEndOfText).toBe(true);
  });
});
