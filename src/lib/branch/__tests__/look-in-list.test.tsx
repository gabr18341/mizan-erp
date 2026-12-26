import { renderToStaticMarkup } from "react-dom/server";
import type { ReactElement } from "react";
import { describe, expect, it, vi } from "vitest";

const B = "bbbbbbbb-0000-4000-8000-000000000002";
vi.mock("next-intl", () => ({ useTranslations: () => Object.assign((k: string) => k, { has: () => true }) }));
vi.mock("next/navigation", () => ({ usePathname: () => "/c/here", useSearchParams: () => new URLSearchParams({ branch: B }), useRouter: () => ({}) }));

import { FixAction } from "@/components/ui/FixAction";
import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { InDialog } from "@/components/ui/Raised";
import { FixScope } from "@/lib/nav/fix-scope";
import type { FixId } from "@/lib/nav/fix-links";

// in a dialog the message is drawn in place; on a page the same action goes with its note (T014-2)
const hrefs = (el: ReactElement) => [...renderToStaticMarkup(<InDialog.Provider value={true}>{el}</InDialog.Provider>).matchAll(/href="([^"]*)"/g)].map((m) => m[1].replaceAll("&amp;", "&"));
const answer = (recorded: object) => ({ ok: false, code: "DUPLICATE", detail: { recorded } }) as never;

// The lists follow the shell's branch; the document he is sent to find may be another branch's.
describe("«look in the list first» opens the list of every branch", () => {
  it("a record that could not be named: its list with no branch, even when the form gave it one; a named one: its page, the branch kept", () => {
    const hidden = answer({ id: "d", label: null, status: "hidden" });
    expect(hrefs(<RecordedBefore answer={hidden} list="/c/sales/quotes" open={(id) => `/c/sales/quotes/${id}`} />)).toEqual(["/c/sales/quotes"]);
    expect(hrefs(<RecordedBefore answer={hidden} list={`/c/hr/employees?x=1&branch=${B}`} />)).toEqual(["/c/hr/employees?x=1"]);
    expect(hrefs(<RecordedBefore answer={hidden} list="#recent-expenses" />)).toEqual(["#recent-expenses"]);
    expect(hrefs(<RecordedBefore answer={hidden} list="/c/expense#recent-expenses" />)).toEqual(["/c/expense#recent-expenses"]);
    expect(hrefs(<RecordedBefore answer={answer({ id: "d", label: "Q-1", status: "posted" })} list="/c/sales/quotes" open={(id) => `/c/sales/quotes/${id}`} />)).toEqual([`/c/sales/quotes/d?branch=${B}`]);
  });
  it("a fix that sends him to one document of a list: a colleague's draft, the receipt that settles an entry, the run that holds a day, a stopped warehouse; the others (a missing warehouse too) keep the branch", () => {
    const go = (id: FixId) => hrefs(<FixScope.Provider value={{ companyId: "c", can: new Proxy({}, { get: () => true }), owner: true }}><FixAction fix={{ id }} /></FixScope.Provider>)[0];
    for (const id of ["drafts", "receipts", "payroll", "warehouseStopped"] as const) expect(go(id).replace(/return=[^&]*/, ""), id).not.toContain("branch");
    expect(go("drafts")).toContain("return="); // and back to where he was, in his branch
    expect(decodeURIComponent(go("drafts"))).toContain(`return=/c/here?branch=${B}`);
    for (const id of ["writeOffs", "stockIn", "cash", "warehouses"] as const) expect(go(id), id).toMatch(new RegExp(`[?&]branch=${B}$`));
  });
});
