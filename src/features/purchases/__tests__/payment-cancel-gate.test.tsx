import { createTranslator } from "next-intl";
import { isValidElement } from "react";
import type { ReactElement, ReactNode } from "react";
import { beforeEach, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";

const at = vi.hoisted(() => ({ shell: null as unknown, payment: null as unknown }));
vi.mock("next-intl/server", () => ({ getLocale: async () => "ar", getTranslations: async (ns?: string) => createTranslator({ locale: "ar", messages: ar, namespace: ns as never }) }));
vi.mock("next/navigation", () => ({ notFound: () => { throw new Error("not found"); }, useRouter: () => ({}) }));
vi.mock("@/app/(app)/[companyId]/shell-data", () => ({ getShell: async () => at.shell }));
vi.mock("@/app/(app)/[companyId]/print-letterhead", () => ({ companyLetterhead: async () => null }));
vi.mock("@/features/purchases/service", () => ({ purchasesService: { payment: async () => at.payment } }));
vi.mock("@/features/accounting/actions", () => ({ cancelVoucherAction: vi.fn() }));
vi.mock("@/features/purchases/components/PaymentPrint", () => ({ PaymentPrint: () => null })); // the paper is not this test's subject

import PaymentPage from "@/app/(app)/[companyId]/purchases/payments/[id]/page";
import { sampleShell } from "@/app/design/sample";
import { PaymentCancel } from "../components/PaymentCancel";

const ID = "d1111111-1111-4111-8111-111111111111";
const payment = { id: ID, number: "PAY-1", status: "posted", supplierId: "s", supplierName: "مورد", partyIdentity: null, date: "2026-12-26", currency: "SDG", amount: 100, discount: 0, reference: null, hasAttachment: false,
  boxName: "الخزينة", notes: null, exchangeRate: 1, branchId: "b", cancelReason: null, sellerSnapshot: null, allocations: [] };

/** The elements of the page: its server parts are run, the others are kept as they are. */
async function drawn(n: ReactNode): Promise<ReactElement[]> {
  if (Array.isArray(n)) return (await Promise.all(n.map(drawn))).flat();
  if (!isValidElement(n)) return [];
  const { type, props } = n as ReactElement<{ children?: ReactNode }>;
  if (typeof type === "function" && type.constructor.name === "AsyncFunction") return drawn(await (type as (p: unknown) => Promise<ReactNode>)(props));
  return [n, ...(await drawn(props.children))];
}
const page = async (can: object, over: object = {}) => {
  at.shell = { ...sampleShell, can: { ...sampleShell.can, purchasePayment: true, costView: true, ...can } };
  at.payment = { ...payment, ...over };
  return drawn(PaymentPage({ params: Promise.resolve({ companyId: sampleShell.company.id, id: ID }), searchParams: Promise.resolve({}) } as never));
};
const has = (els: ReactElement[]) => els.some((e) => e.type === PaymentCancel);
const amount = (els: ReactElement[]) => els.length > 5; // the page itself is there, not a refusal

beforeEach(() => { at.shell = at.payment = null; });

it("«ألغِ السداد» is there for cash.vouchers.post on a posted payment, and not without the right or once cancelled", async () => {
  const [may, mayNot, gone] = [await page({ vouchers: true }), await page({ vouchers: false }), await page({ vouchers: true }, { status: "cancelled", cancelReason: "مكرر" })];
  expect([may, mayNot, gone].map(amount)).toEqual([true, true, true]);
  expect([may, mayNot, gone].map(has)).toEqual([true, false, false]);
  expect(gone.find((e) => (e.props as Record<string, unknown>)["data-testid"] === "payment-cancel-reason")?.props).toMatchObject({ children: "أُلغي هذا السداد: مكرر" });
});
