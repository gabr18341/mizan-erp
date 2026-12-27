import { createTranslator } from "next-intl";
import { beforeEach, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import { driveForm } from "@/lib/__tests__/form-driver";

const act = vi.hoisted(() => ({ cancel: vi.fn(), refresh: vi.fn(), success: vi.fn() }));
vi.mock("../actions", () => ({ cancelInvoiceAction: act.cancel }));
vi.mock("next-intl", async (real) => ({ ...(await real<object>()), useTranslations: (ns?: string) => createTranslator({ locale: "ar", messages: ar, namespace: ns as never }), useLocale: () => "ar" }));
vi.mock("next/navigation", () => ({ useRouter: () => ({ refresh: act.refresh }) }));
vi.mock("@/lib/hooks/useNotify", async (real) => ({ ...(await real<object>()), useNotify: () => ({ success: act.success, dismiss: vi.fn(), warning: vi.fn() }) }));

import { InvoiceCancel } from "../components/InvoiceCancel";
import { NegativeCashDialog } from "@/components/NegativeCashDialog";

beforeEach(() => { act.cancel.mockReset(); act.refresh.mockReset(); act.success.mockReset(); });
const tick = () => new Promise((r) => setTimeout(r, 5));
const S = ar.sales.invoice.cancel;
const inv = { id: "i", number: "INV-1", deliveryMode: "immediate" as const, allocated: "0", total: "100", lines: [] };
type Dialog = { title: string; stall?: { message: string }; open: boolean; confirmLabel: string; cancelLabel: string; confirmDisabled?: boolean; pending: boolean; onConfirm: () => void; onClose: () => void; notices: React.ReactNode;
  reason?: { value: string; required?: boolean; maxLength?: number; error?: string; onChange: (v: string) => void } };
const opened = (over: Partial<Parameters<typeof InvoiceCancel>[0]> = {}) => {
  const f = driveForm(<InvoiceCancel companyId="c" inv={inv} returned="0" canCancelReceipt {...over} />);
  const dialog = () => f.elements().find((e) => "onConfirm" in e.props && "confirmLabel" in e.props)!.props as unknown as Dialog;
  (f.elements().find((e) => e.props.variant === "danger")!.props.onClick as () => void)();
  const asked = () => f.elements().find((e) => "accounts" in e.props && "onAnswer" in e.props)?.props as unknown as Parameters<typeof NegativeCashDialog>[0] | undefined;
  const text = () => JSON.stringify(dialog().notices, (k, v) => (k === "_owner" || k === "_store" ? undefined : v));
  return { f, dialog, asked, text };
};
const ok = { ok: true, data: { status: "cancelled" }, warnings: [] };

it("asks for a reason, sends it trimmed and once, says it, and reads the page again", async () => {
  let answer: (v: unknown) => void = () => {};
  act.cancel.mockReturnValue(new Promise((r) => { answer = r; }));
  const { dialog } = opened();
  expect(dialog()).toMatchObject({ open: true, confirmLabel: "ألغِ الفاتورة", cancelLabel: "تراجع", confirmDisabled: false, reason: { required: true, value: "", maxLength: 400 } });
  dialog().reason!.onChange("  سُجّلت مرتين ");
  dialog().onConfirm();
  dialog().onConfirm();
  expect(dialog().pending).toBe(true);
  answer(ok);
  await tick();
  expect(act.cancel.mock.calls).toEqual([[{ companyId: "c", invoiceId: "i", reason: "سُجّلت مرتين" }]]);
  expect(act.success.mock.calls).toEqual([["أُلغيت الفاتورة.", { doc: expect.objectContaining({ id: "i", label: "INV-1" }) }]]);
  expect([act.refresh.mock.calls.length, dialog().open]).toEqual([1, false]);
});

it("refused: said in the dialog, which stays open with the reason; opened again it is clean", async () => {
  act.cancel.mockResolvedValue({ ok: false, code: "IN_USE", detail: { reason: "has_settlements" } });
  const { f, dialog, text } = opened();
  dialog().reason!.onChange("خطأ");
  dialog().onConfirm();
  await tick();
  expect([dialog().open, dialog().reason!.value, act.refresh.mock.calls.length, act.success.mock.calls.length]).toEqual([true, "خطأ", 0, 0]);
  expect(text()).toContain(S.block.settled);
  dialog().onClose();
  (f.elements().find((e) => e.props.variant === "danger")!.props.onClick as () => void)();
  expect([text().includes(S.block.settled), dialog().reason!.value]).toEqual([false, "خطأ"]);
});

it("no answer, then pressed again: cancelled already by the first press, so the page is read again and nothing is refused", async () => {
  act.cancel.mockRejectedValueOnce(new Error("offline")).mockResolvedValueOnce({ ok: false, code: "DOCUMENT_NOT_DRAFT", detail: { status: "cancelled" } });
  const { dialog, text } = opened();
  dialog().reason!.onChange("خطأ");
  dialog().onConfirm();
  await tick();
  expect([dialog().open, text().includes(ar.errors.network)]).toEqual([true, true]);
  dialog().onConfirm();
  await tick();
  expect([dialog().open, act.refresh.mock.calls.length]).toEqual([false, 1]);
});

it("below zero: asked; «ارجع» leaves the invoice and says so, «سجّل رغم ذلك» sends the same cancel with the figure he saw", async () => {
  const below = { ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "cash_account_id", code: "balance_negative", cash_account_id: "b", name: "الخزينة", kind: "cash", currency: "SDG", balance_before: 30, amount: 100, balance_after: -70 }] } };
  act.cancel.mockResolvedValueOnce(below).mockResolvedValueOnce(below).mockResolvedValueOnce(ok);
  const { dialog, asked, text } = opened();
  dialog().reason!.onChange("خطأ");
  dialog().onConfirm();
  await tick();
  expect(asked()?.accounts).toMatchObject([{ cashAccountId: "b", figures: { before: 30, amount: 100, after: -70 } }]);
  expect(dialog().stall, "his thinking over the question is no silence of the server").toBeUndefined();
  asked()!.onAnswer(false);
  await tick();
  expect([asked(), dialog().open, text().includes(S.refused.balance), act.cancel.mock.calls.length]).toEqual([undefined, true, true, 1]);
  dialog().onConfirm();
  await tick();
  asked()!.onAnswer(true);
  await tick();
  expect(act.cancel.mock.calls[2]).toEqual([{ companyId: "c", invoiceId: "i", reason: "خطأ", cashConfirm: [{ cashAccountId: "b", balanceAfter: -70 }] }]);
  expect([dialog().open, act.refresh.mock.calls.length]).toEqual([false, 1]);
});

it("what the page knows already: the sentence, no reason to write and no way to send; a warning does not stop it", () => {
  const known = opened({ returned: "40", warning: "تحذير" });
  expect(known.dialog()).toMatchObject({ confirmDisabled: true, reason: undefined });
  expect([known.text().includes(S.block.returned), known.text().includes("تحذير")]).toEqual([true, false]);
  const warned = opened({ warning: "تحذير" });
  expect([warned.dialog().confirmDisabled, warned.text().includes("تحذير")]).toEqual([false, true]);
});

it("a server that never answers: the dialog can say so and be closed; the number stays in one piece in its title", () => {
  const { dialog } = opened({ inv: { ...inv, number: "INV-MAIN-000151" } });
  expect(dialog().stall).toEqual({ message: ar.ui.dialog.stalled });
  expect(dialog().title).toBe("إلغاء الفاتورة \u2068INV\u2011MAIN\u2011000151\u2069");
});
