import { createTranslator } from "next-intl";
import { isValidElement } from "react";
import type { ReactElement, ReactNode } from "react";
import { beforeEach, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";

const at = vi.hoisted(() => ({ shell: null as unknown, invoice: null as unknown, facts: vi.fn(), counts: vi.fn() }));
vi.mock("next-intl/server", () => ({ getLocale: async () => "ar", getTranslations: async (ns?: string) => createTranslator({ locale: "ar", messages: ar, namespace: ns as never }) }));
vi.mock("next/navigation", () => ({ notFound: () => { throw new Error("not found"); }, useRouter: () => ({}) }));
vi.mock("@/app/(app)/[companyId]/shell-data", () => ({ getShell: async () => at.shell }));
vi.mock("@/app/(app)/[companyId]/with-slips", () => ({ WithSlips: ({ children }: { children: ReactNode }) => children }));
vi.mock("@/features/attachments/service", () => ({ attachmentsService: { list: async () => null } }));
vi.mock("@/features/pos-review/service", () => ({ posReviewService: { openReviewOf: async () => null } }));
vi.mock("@/features/sales/service", () => ({ salesService: { invoice: async () => at.invoice, whatsappTemplates: async () => ({}), cancelFacts: at.facts, countsAfterSale: at.counts } }));
vi.mock("../actions", () => ({}));

import InvoicePage from "@/app/(app)/[companyId]/sales/invoices/[id]/page";
import { sampleInvoice } from "@/app/design/deliveries-sample";
import { sampleShell } from "@/app/design/sample";
import type { InvoiceDetail } from "@/types/sales";
import { InvoiceCancel } from "../components/InvoiceCancel";

/** The elements of the page: its server parts are run, the others are kept as they are. */
async function drawn(n: ReactNode): Promise<ReactElement[]> {
  if (Array.isArray(n)) return (await Promise.all(n.map(drawn))).flat();
  if (!isValidElement(n)) return [];
  const { type, props } = n as ReactElement<{ children?: ReactNode; warning?: ReactNode; action?: ReactNode }>;
  if (typeof type === "function" && type.constructor.name === "AsyncFunction") return drawn(await (type as (p: unknown) => Promise<ReactNode>)(props));
  return [n, ...(await drawn(props.warning)), ...(await drawn(props.action)), ...(await drawn(props.children))];
}
const page = async (can: object = {}, over: Partial<InvoiceDetail> = {}) => {
  at.shell = { ...sampleShell, can: { ...sampleShell.can, salesCancel: true, stockCount: true, journal: true, vouchers: true, returnPost: false, deliveryPost: false, ...can } };
  at.invoice = { ...sampleInvoice, deliveryMode: "immediate", ...over };
  return drawn(InvoicePage({ params: Promise.resolve({ companyId: sampleShell.company.id, id: sampleInvoice.id }), searchParams: Promise.resolve({}) } as never));
};
const button = (els: ReactElement[]) => els.find((e) => e.type === InvoiceCancel)?.props as Parameters<typeof InvoiceCancel>[0] | undefined;
const by = (els: ReactElement[], id: string) => els.find((e) => (e.props as Record<string, unknown>)["data-testid"] === id);
const hrefs = (els: ReactElement[]) => els.map((e) => (e.props as { href?: string }).href).filter((h): h is string => !!h);

beforeEach(() => { at.facts.mockReset().mockResolvedValue({ returned: "0" }); at.counts.mockReset().mockResolvedValue([]); });

it("«ألغِ الفاتورة» is there for sales.invoice.cancel on a posted office sale, though no other button is", async () => {
  expect(button(await page())).toMatchObject({ inv: { id: sampleInvoice.id }, returned: "0", canCancelReceipt: true, warning: undefined });
  expect(button(await page({ vouchers: false }))).toMatchObject({ canCancelReceipt: false });
});

it("not without the right, on a draft or a cancelled one; what stands against it is then not read", async () => {
  for (const els of [await page({ salesCancel: false }), await page({}, { status: "draft" }), await page({}, { status: "cancelled" })]) {
    expect(els.length).toBeGreaterThan(5);
    expect(button(els)).toBeUndefined();
  }
  expect([at.facts.mock.calls.length, at.counts.mock.calls.length]).toEqual([0, 0]);
});

it("a till's sale: no button, one line for who could cancel, none for the others", async () => {
  const till = await page({}, { origin: "pos" });
  expect([button(till), by(till, "invoice-till")?.props]).toMatchObject([undefined, { children: "فاتورة نقطة بيع: لا تُلغى من هنا، سجّل مرتجعاً." }]);
  expect(by(await page({ salesCancel: false }, { origin: "pos" }), "invoice-till")).toBeUndefined();
  // with the return beside it, so the row of buttons is there
  const both = await page({ returnPost: true }, { origin: "pos" });
  expect([hrefs(both).some((h) => h.endsWith("/return")), button(both), !!by(both, "invoice-till")]).toEqual([true, undefined, true]);
});

it("a count posted after it: the warning, with the count's page only for who may open counts", async () => {
  at.counts.mockResolvedValue([{ id: "k1", number: "CNT-1" }]);
  const may = await page(), mayNot = await page({ stockCount: false, stockCountPost: false });
  for (const els of [may, mayNot]) expect(by(els, "invoice-counted-after")?.props).toMatchObject({ children: ar.sales.invoice.cancel.counted });
  expect([may, mayNot].map((els) => hrefs(els).some((h) => h.includes("/inventory/counts/k1")))).toEqual([true, false]);
});

it("a cancelled one says why, who and when, a till's too; the reversal is for who may open an entry", async () => {
  const cancelled = { reason: "سُجّلت مرتين", by: { email: null, role: "owner" }, at: "2026-12-27 14:05", reversalId: "e1" };
  for (const origin of ["backoffice", "pos"] as const) {
    const els = await page({}, { status: "cancelled", origin, cancelled });
    expect(by(els, "invoice-cancelled")?.props).toMatchObject({ children: "أُلغيت هذه الفاتورة: سُجّلت مرتين" });
    expect(els.flatMap((e) => (e.props as { children?: ReactNode }).children)).toContain("27/12/2026 14:05");
    expect(hrefs(els).some((h) => h.includes("/accounting/journals/e1"))).toBe(true);
  }
  expect(hrefs(await page({ journal: false }, { status: "cancelled", cancelled })).some((h) => h.includes("journals"))).toBe(false);
  expect(by(await page({}, { status: "cancelled", cancelled: { reason: null, by: null, at: null, reversalId: null } }), "invoice-cancelled")?.props).toMatchObject({ children: "أُلغيت هذه الفاتورة." });
});
