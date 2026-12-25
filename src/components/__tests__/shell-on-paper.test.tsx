import type { ReactNode } from "react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { renderToStaticMarkup } from "react-dom/server";
import { beforeEach, describe, expect, it, vi } from "vitest";

const at = vi.hoisted(() => ({ loggedOut: false }));
vi.mock("next-intl", async (real) => ({ ...(await real<object>()), ...(await import("@/lib/print/__tests__/paper-intl")).intl }));
vi.mock("next-intl/server", async () => (await import("@/lib/print/__tests__/paper")).mocks.intlServer);
vi.mock("next/navigation", () => ({ useRouter: () => ({}), usePathname: () => "/33333333-3333-4333-8333-333333333333/sales/invoices", useSearchParams: () => new URLSearchParams() }));
vi.mock("@/features/platform/actions", () => ({ logoutAction: vi.fn(), logoutEverywhereAction: vi.fn(), setLocaleAction: vi.fn() }));
vi.mock("@/features/accounting/actions", () => ({ setExchangeRateAction: vi.fn() }));
vi.mock("@/features/alerts/actions", () => ({ alertCountsAction: vi.fn() }));
vi.mock("@/lib/hooks/useActionMutation", () => ({ useActionMutation: () => ({ isError: at.loggedOut }) }));

import "@/lib/print/__tests__/paper"; // the Arabic catalog
import { AppShell } from "@/components/AppShell";
import { SignOutDialog } from "@/components/SignOutDialog";
import { Alert } from "@/components/ui/Alert";
import { ReturnBanner } from "@/components/ReturnBanner";
import { sampleShell } from "@/app/design/sample";
import type { ShellData } from "@/types/platform";

// What the shell says to the person at the screen is never on a printed page, by the style sheet alone: Ctrl+P before the page's own code runs
// has no print class on <html> yet. The classes below are display:none !important in every print (app.css); the browser's half of this is in
// e2e/print-document.spec.ts.
const HIDDEN = /(?:^| )(?:mz-no-print|mz-mobilebar|mz-sidebar|mz-skip)(?: |$)/;
const VOID = /^(?:img|input|br|hr|meta|link)$/;
/** The text of the page that no print-hidden element holds. */
function onPaper(html: string): string {
  const open: boolean[] = [];
  let out = "";
  for (const m of html.matchAll(/<(\/?)([a-zA-Z][\w-]*)([^>]*?)(\/?)>|([^<]+)/g)) {
    if (m[5] !== undefined) { if (!open.some(Boolean)) out += m[5]; }
    else if (m[1]) open.pop();
    else if (!m[4] && !VOID.test(m[2])) open.push(HIDDEN.test(/class="([^"]*)"/.exec(m[3])?.[1] ?? ""));
  }
  return out.trim();
}
const shell = (over: Partial<ShellData>, rate: Parameters<typeof AppShell>[0]["rate"] = null, children: ReactNode = "الورقة") => renderToStaticMarkup(
  <QueryClientProvider client={new QueryClient()}><AppShell logos={{ top: null, side: null }} data={{ ...sampleShell, ...over }} rate={rate}>{children}</AppShell></QueryClientProvider>);
const company = (status: string) => ({ company: { ...sampleShell.company, status: status as ShellData["company"]["status"] }, trialDaysLeft: null });
const stale = { currency: "USD", rate: "2600", effectiveAt: "2026-12-01T00:00:00Z", stale: true } as const;
beforeEach(() => { at.loggedOut = false; });

describe("only the page is on paper", () => {
  it.each([
    ["a trial and no dollar rate", {}, null, 2], ["a trial that ended, an old rate", { trialDaysLeft: 0 }, stale, 2],
    ["past due", company("past_due"), null, 2], ["read only", company("read_only"), null, 2], ["suspended", company("suspended"), null, 2],
    ...(["trialEnding", "ending", "grace", "readOnly", "suspended"] as const).map((key) => [`renewal: ${key}`, { renewal: { key, tone: "warn" as const, days: 3 } }, null, 2] as const),
    ["permissions not read", { permissionsUnavailable: true }, null, 3],
  ] as [string, Partial<ShellData>, typeof stale | null, number][])("%s", (_name, over, rate, notices) => {
    const html = shell(over, rate);
    expect(html.match(/class="mz-banner /g), "the notices are on the screen").toHaveLength(notices);
    expect(onPaper(html)).toBe("الورقة");
  });
  it("a sign-out that failed", () => {
    at.loggedOut = true;
    // it is said in the dialog of «اخرج» (T010), never by the shell on the page
    const html = renderToStaticMarkup(<QueryClientProvider client={new QueryClient()}><SignOutDialog onClose={() => {}} onOut={() => {}} /></QueryClientProvider>);
    expect(html).toMatch(/class="mz-banner mz-banner--error mz-no-print"/);
    expect(shell({})).not.toContain("mz-banner--error");
  });
  it("the page's own notice stays on its paper (a partial statement says so)", () => {
    expect(onPaper(shell({}, null, <Alert>كشف جزئي</Alert>))).toBe("كشف جزئي");
  });
  it("the way back to where a fix link was pressed", async () => {
    const C = sampleShell.company.id;
    const html = renderToStaticMarkup(await ReturnBanner({ companyId: C, searchParams: { return: `/${C}/sales` } }));
    expect(html).toContain("mz-banner");
    expect(onPaper(html)).toBe("");
  });
});
