import path from "node:path";
import { NextIntlClientProvider, createTranslator } from "next-intl";
import { isValidElement } from "react";
import type { ReactElement, ReactNode } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { beforeEach, describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";

// The page of a supplier's bill for an import (T013 PR 4b), really run over the real client: it is ONE RECORD (branch-lists.test.tsx). The shell's branch does not narrow it: the bill of
// another branch is shown, and its links keep the shell's. Who cannot reach its branch is given no row by the database (RLS: t13_expense_who, exw_06), and the page says it is not there.
const at = vi.hoisted(() => ({ client: null as unknown, shell: null as unknown }));
vi.mock("next-intl/server", () => ({ getLocale: async () => "ar", getTranslations: async (ns?: string) => createTranslator({ locale: "ar", messages: ar, namespace: ns as never }) }));
vi.mock("next/navigation", () => ({ notFound: () => { throw new Error("not found"); }, redirect: () => {}, useRouter: () => ({ refresh: () => {} }), usePathname: () => "/", useSearchParams: () => new URLSearchParams() }));
vi.mock("@/lib/supabase/server", () => ({ createServerClient: async () => at.client }));
vi.mock("@/app/(app)/[companyId]/shell-data", () => ({ getShell: async () => at.shell }));
import { sampleShell } from "@/app/design/sample";
import { restDouble } from "@/lib/branch/__tests__/rest-double";

const C = sampleShell.company.id, [A, B] = sampleShell.branches.map((b) => b.id);
const ID = "aaaaaaaa-0000-4000-8000-000000000001", ENTRY = "aaaaaaaa-0000-4000-8000-000000000002", S = "aaaaaaaa-0000-4000-8000-000000000003", ACC = "aaaaaaaa-0000-4000-8000-000000000004";
/** recorded in branch A */
const bill = { id: ID, company_id: C, number: "IEX-7", status: "posted", branch_id: A, supplier_id: S, account_id: ACC, currency: "SDG", amount: 300, tax_amount: 51, exchange_rate: 1, amount_base: 300, tax_base: 51, expense_date: "2026-12-20", document_date: null, due_date: "2026-12-30",
  known_due_date: "2026-12-30", reference: "S-2", description: null, attachment_path: null, journal_entry_id: ENTRY, cancel_date: null, cancel_reason: null, cancel_request_id: null };
async function draw(node: ReactNode | Promise<ReactNode>): Promise<ReactNode> {
  const n = await node;
  if (Array.isArray(n)) return Promise.all(n.map((c) => draw(c as ReactNode))) as never;
  if (!isValidElement(n)) return n;
  const { type, props } = n as ReactElement<{ children?: ReactNode }>;
  if (typeof type === "function" && type.constructor.name === "AsyncFunction") return draw((type as (p: unknown) => Promise<ReactNode>)(props));
  return props.children === undefined ? n : { ...n, props: { ...props, children: await draw(props.children) } } as never;
}
let urls: string[] = [];
async function open(branch: string | null, rows: object[] = [bill], page = "purchases/expenses/[id]") {
  const d = restDouble({ purchase_expenses: rows as never, suppliers: [{ id: S, company_id: C, name: "وكيل الشحن", payment_terms_days: 10 }], accounts: [{ id: ACC, company_id: C, code: "5123", name_ar: "نولون بحري", name_en: null }],
    vouchers: [] }, (name) => (name === "report_ap_aging" ? { rows: [{ items: [{ kind: "credit", source_type: "purchase_expense", number: "IEX-7", currency: "SDG", owed: 351, open: 351 }] }], branch_scoped: false } : null));
  at.client = { from: (t: string) => d.client.from(t), rpc: (...a: Parameters<typeof d.client.rpc>) => d.client.rpc(...a), auth: { getClaims: async () => ({ data: { claims: { sub: "me" } }, error: null }) } };
  urls = d.urls;
  const { default: Page } = (await import(/* @vite-ignore */ path.resolve("src/app/(app)/[companyId]", page, "page.tsx"))) as { default: (p: unknown) => ReactNode };
  const tree = await draw(Page({ params: Promise.resolve({ companyId: C, id: ID }), searchParams: Promise.resolve(branch ? { branch } : {}) }));
  return renderToStaticMarkup(<NextIntlClientProvider locale="ar" messages={ar} timeZone="UTC">{tree}</NextIntlClientProvider>);
}
beforeEach(() => { vi.spyOn(console, "error").mockImplementation(() => {}); at.shell = { ...sampleShell, can: new Proxy({}, { get: () => true }) }; });

describe("a supplier's bill is one record", () => {
  it("is the same whatever branch the shell stands on: its own, another, or all", async () => {
    const own = await open(A), asked = [...urls], other = await open(B), askedOther = [...urls], all = await open(null);
    for (const html of [own, other, all]) for (const x of ["IEX-7", "وكيل الشحن", "351", "نولون بحري"]) expect(html).toContain(x);
    expect(askedOther).toEqual(asked);                                            // the same reads
    expect(askedOther.filter((u) => u.includes(B) || u.includes("branch_id"))).toEqual([]);   // none of them by a branch
    const plain = (s: string) => s.replaceAll(/[?&](amp;)?branch=[0-9a-f-]{36}/g, "");
    expect(plain(other)).toBe(plain(own));
    expect(other).toContain(`branch=${B}`);                                       // its links stay where the person is
  });
  it("is not there for who is given no row: a member of another branch", async () => {
    await expect(open(B, [])).rejects.toThrow("not found");
    expect(urls.every((u) => u.startsWith("purchase_expenses?"))).toBe(true);      // and nothing else of it was asked
  });
  it("a payment's page, which it stands beside in the list, does the same", async () => {
    await expect(open(B, [], "purchases/payments/[id]")).rejects.toThrow("not found");
    expect(urls.filter((u) => u.includes(B) || u.includes("branch_id=")) ).toEqual([]);
  });
});
