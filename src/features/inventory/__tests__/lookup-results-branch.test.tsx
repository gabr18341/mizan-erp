import { NextIntlClientProvider } from "next-intl";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import type { LookupResult } from "@/types/inventory";
import { LookupResults } from "../components/LookupResults";

// T007 Task 8 (follow-up of the Task 6 re-review): an item opened from the search keeps the shell's branch, like the row links and
// Enter-to-open of the items list.
const C = "11111111-1111-4111-8111-111111111111";
const I = "22222222-2222-4222-8222-222222222222";
const B = "33333333-3333-4333-8333-333333333333";

const result = { items: [{ id: I, code: "00123", nameAr: "سكر", nameEn: null, match: "code", matchedItemUnitId: null, units: [] }], warnings: [] } as unknown as LookupResult;

const render = (currentBranch?: string | null) => renderToStaticMarkup(
  <NextIntlClientProvider locale="ar" messages={ar} timeZone="Africa/Khartoum">
    <LookupResults companyId={C} result={result} currentBranch={currentBranch} />
  </NextIntlClientProvider>,
);

describe("LookupResults item links", () => {
  it("carry the current branch", () => {
    expect(render(B)).toContain(`href="/${C}/inventory/items/${I}?branch=${B}"`);
  });
  it("carry no branch when none is chosen", () => {
    const html = render(null);
    expect(html).toContain(`href="/${C}/inventory/items/${I}"`);
    expect(html).not.toContain("branch=");
    expect(render()).not.toContain("branch=");
  });
});
