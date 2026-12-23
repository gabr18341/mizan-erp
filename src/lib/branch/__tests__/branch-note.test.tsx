import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { createTranslator, NextIntlClientProvider } from "next-intl";
import type { ReactElement } from "react";
import { renderToReadableStream } from "react-dom/server";
import { describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";

vi.mock("next-intl/server", () => ({ getLocale: async () => "ar", getTranslations: async (ns?: string) => createTranslator({ locale: "ar", messages: ar, namespace: ns as never }) }));
vi.mock("next/navigation", () => ({ useRouter: () => ({}), usePathname: () => "/", useSearchParams: () => new URLSearchParams() }));
vi.mock("@/features/accounting/actions", () => ({ cancelVoucherAction: async () => undefined, postVoucherAction: async () => undefined }));

import { BranchEmpty, BranchNote } from "@/components/BranchNote";
import { VouchersManager } from "@/features/accounting/components/VouchersManager";
import { CustomersList } from "@/features/sales/components/CustomersList";
import { QuoteList } from "@/features/sales/components/QuoteList";
import { documentPlace } from "../document-default";
import { branchScope } from "../list-scope";

const branches = [{ id: "a", code: "A", isActive: true, nameAr: "الفرع الرئيسي", nameEn: null }, { id: "b", code: "B", isActive: true, nameAr: "فرع الخرطوم", nameEn: null }];
const scope = (sp: Record<string, string>, allBranches = true) => branchScope({ allBranches, branches }, sp, "/c/list");
async function html(el: ReactElement): Promise<string> {
  const stream = await renderToReadableStream(<NextIntlClientProvider locale="ar" messages={ar} timeZone="Africa/Khartoum"><QueryClientProvider client={new QueryClient()}>{el}</QueryClientProvider></NextIntlClientProvider>);
  await stream.allReady;
  return (await new Response(stream).text()).replace(/<!--.*?-->/g, "").replaceAll("&amp;", "&");
}

describe("the line of a list narrowed to the shell's branch", () => {
  it("names the branch and links to the same list in every branch, its filters kept", async () => {
    const out = await html(<BranchNote scope={scope({ branch: "b", tab: "drafts" })} />);
    expect(out).toContain("يُعرض هنا ما يخص فرع الخرطوم فقط.");
    expect(out).toMatch(/href="\/c\/list\?tab=drafts"[^>]*>.*اعرض كل الفروع/);
    expect(await html(<BranchNote scope={scope({ branch: "b" }, false)} />)).toContain("اعرض كل فروعك");
  });
  it("no branch chosen: no line", async () => { expect(await html(<BranchNote scope={scope({})} />)).toBe(""); });
  it("brought to a draft of another branch: says where it is", async () => {
    expect(await html(<BranchNote scope={scope({ branch: "b" })} landed={branches[0]} />)).toContain("مسودة هذا العرض في الفرع الرئيسي");
  });
});

describe("an empty list never says of the company what it knows of one branch", () => {
  it("narrowed: the branch, and the same search in all; whole: the page's own words", async () => {
    const own = ar.sales.quotes.empty;
    const quotes = (sp: Record<string, string>, filtered = false) => html(<QuoteList companyId="c" rows={[]} branch={sp.branch ?? null} scope={scope(sp)} canCreate={false} filtered={filtered} />);
    expect(await quotes({})).toContain(own);
    const out = await quotes({ branch: "b" });
    expect(out).not.toContain(own);
    expect(out).toContain("لا يوجد هنا شيء في فرع الخرطوم");
    expect(await quotes({ branch: "b", status: "sent" }, true)).toMatch(/لا نتيجة في فرع الخرطوم.*href="\/c\/list\?status=sent".*ابحث في كل الفروع/);
    expect(await html(<BranchEmpty scope={null}>نص الصفحة</BranchEmpty>)).toContain("نص الصفحة");
  });
  it("customers: a search that finds nobody in the branch offers it in all, with the words typed", async () => {
    const list = (sp: Record<string, string>) => html(<CustomersList companyId="c" rows={[]} more={false} filters={{ q: "علي", status: "active", city: "", categoryId: "" }} categories={[]} cities={[]} keep={{}} scope={scope(sp)} canManage={false} />);
    expect(await list({ q: "علي" })).toContain(ar.sales.customers.emptySearch);
    const out = await list({ q: "علي", branch: "b" });
    expect(out).not.toContain(ar.sales.customers.emptySearch);
    expect(out).toContain(`href="/c/list?q=${encodeURIComponent("علي")}"`);
  });
});

it("customers of a branch: one open to every branch is marked so, in his name's own cell; with none chosen no one is", async () => {
  const who = (id: string, allBranches: boolean, isCash = false) => ({ id, code: id, name: id, phone: null, currency: "SDG", isCash, priceListId: null, isActive: true, creditLimit: null, allBranches, branchIds: allBranches ? [] : ["b"],
    customerType: "individual", taxNumber: null, commercialRegistration: null }) as never;
  const marks = async (sp: Record<string, string>) => (await html(<CustomersList companyId="c" rows={[who("open", true), who("mine", false), who("cash", true, true)]} more={false} filters={{ q: "", status: "active", city: "", categoryId: "" }} categories={[]} cities={[]} keep={{}} scope={scope(sp)} canManage={false} />))
    .split("<tr").filter((r) => r.includes(ar.sales.customers.branchesAll)).map((r) => /customer-(\w+)/.exec(r)?.[1]);
  expect(await marks({ branch: "b" })).toEqual(["open"]);
  expect(await marks({})).toEqual([]);
});

it("the vouchers page (a client list): its empty state is the one the page gives it, else its own", async () => {
  const page = (empty?: ReactElement) => html(<VouchersManager companyId="c" vouchers={[]} boxes={[]} accounts={[]} canPost={false} place={documentPlace(branches, "b", "ar")} scope={scope({ branch: "b" })} empty={empty} />);
  expect(await page()).toContain(ar.accounting.vouchers.empty);
  const out = await page(<BranchEmpty scope={scope({ branch: "b" })}>{null}</BranchEmpty>);
  expect(out).toContain("لا يوجد هنا شيء في فرع الخرطوم");
  expect(out).not.toContain(ar.accounting.vouchers.empty);
});
