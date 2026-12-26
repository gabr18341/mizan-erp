import { expect } from "@playwright/test";
import type { Locator, Page } from "@playwright/test";

export type NoticeKind = "success" | "error" | "warning";

/** The notes of the notification centre (T014-2) on the screen now, of one kind. */
export const notices = (page: Page, kind?: NoticeKind): Locator => page.locator(`[data-testid=note]${kind ? `[data-kind=${kind}]` : ""}`);

/** The person closes every note on the screen (a success of the step before would still be there for a few seconds). */
export async function closeNotices(page: Page): Promise<void> {
  const shut = notices(page).getByRole("button", { name: /^(أغلق|Close)/ });
  // one that leaves by itself meanwhile is no failure
  while (await shut.count()) await shut.first().click({ timeout: 1_000 }).catch(() => undefined);
}

/** One note of this kind says this; returns it, for its link or its action. */
export async function expectNotice(page: Page, kind: NoticeKind, text: string | RegExp, options?: { timeout?: number }): Promise<Locator> {
  const note = notices(page, kind).filter({ hasText: text });
  await expect(note).toHaveCount(1, options);
  await expect(note).toBeVisible();
  return note;
}
