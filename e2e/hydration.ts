// Preview specs run against a production build, and a click that lands before React has hydrated the page is lost (CI: «أضف سطراً»
// once added no row). `hydrated` waits until React has attached its handlers to the element itself (React stores the props of a
// hydrated DOM node under a `__reactProps$…` key; for a submit button the form's onSubmit counts), `clickHydrated` then clicks. Use it as the FIRST action after `page.goto` whenever
// that action needs React (opening a dialog, adding a row, ticking a radio); typing into a field already follows the pattern of
// round4.spec.ts (fill, then wait for the parent to show the value).
import { expect, type Locator } from "@playwright/test";

export async function hydrated(target: Locator): Promise<void> {
  const el = target.first();
  await expect(el).toBeVisible();
  await expect
    .poll(
      () =>
        el.evaluate((node) => {
          // the handler may sit on the element or, for a submit button, on its form (onSubmit)
          const hasHandler = (n: Element | null) =>
            !!n &&
            Object.keys(n).some((k) => {
              if (!k.startsWith("__reactProps$")) return false;
              const props = (n as unknown as Record<string, Record<string, unknown>>)[k];
              return Object.keys(props).some((p) => /^on[A-Z]/.test(p) && typeof props[p] === "function");
            });
          return hasHandler(node) || hasHandler(node.closest("form"));
        }),
      { message: "the page has not hydrated yet (no React handler on the element)", timeout: 15_000 },
    )
    .toBe(true);
}

export async function clickHydrated(target: Locator): Promise<void> {
  await hydrated(target);
  await target.click();
}
