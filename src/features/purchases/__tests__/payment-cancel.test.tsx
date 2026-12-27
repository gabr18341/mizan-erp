import { createTranslator } from "next-intl";
import { beforeEach, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import { driveForm } from "@/lib/__tests__/form-driver";

const act = vi.hoisted(() => ({ cancel: vi.fn(), refresh: vi.fn() }));
vi.mock("@/features/accounting/actions", () => ({ cancelVoucherAction: act.cancel }));
vi.mock("next-intl", async (real) => ({ ...(await real<object>()), useTranslations: (ns?: string) => createTranslator({ locale: "ar", messages: ar, namespace: ns as never }), useLocale: () => "ar" }));
vi.mock("next/navigation", () => ({ useRouter: () => ({ refresh: act.refresh }) }));

import { PaymentCancel } from "../components/PaymentCancel";

beforeEach(() => { act.cancel.mockReset(); act.refresh.mockReset(); });
const tick = () => new Promise((r) => setTimeout(r, 5));
type Dialog = { open: boolean; confirmLabel: string; cancelLabel: string; onConfirm: () => void; reason: { value: string; required?: boolean; maxLength?: number; onChange: (v: string) => void } };
const opened = () => {
  const f = driveForm(<PaymentCancel companyId="c" voucherId="v" number="PAY-1" />);
  const dialog = () => f.elements().find((e) => "onConfirm" in e.props)!.props as Dialog;
  (f.elements().find((e) => e.props.variant === "danger")!.props.onClick as () => void)();
  return { f, dialog, error: () => f.elements().find((e) => e.props.testId === "payment-cancel-error")?.props.error };
};

it("asks for a reason, sends it trimmed, once, and reads the page again", async () => {
  let answer: (v: unknown) => void = () => {};
  act.cancel.mockReturnValue(new Promise((r) => { answer = r; }));
  const { dialog } = opened();
  expect(dialog()).toMatchObject({ open: true, confirmLabel: "ألغِ السداد", cancelLabel: "تراجع", reason: { required: true, value: "", maxLength: 400 } });
  dialog().reason.onChange("  سداد مكرر ");
  dialog().onConfirm();
  dialog().onConfirm();
  answer({ ok: true, data: { status: "cancelled" }, warnings: [] });
  await tick();
  expect(act.cancel.mock.calls).toEqual([[{ companyId: "c", voucherId: "v", reason: "سداد مكرر" }]]);
  expect(act.refresh).toHaveBeenCalledTimes(1);
  expect(dialog().open).toBe(false);
});

it("cancelled by a colleague meanwhile: the page is read again, no error", async () => {
  act.cancel.mockResolvedValue({ ok: false, code: "DOCUMENT_NOT_DRAFT", detail: { status: "cancelled" } });
  const { dialog, error } = opened();
  dialog().onConfirm();
  await tick();
  expect([act.refresh.mock.calls.length, error()]).toEqual([1, undefined]);
});

it("refused, or no answer: said on the page, and the reason he wrote is kept", async () => {
  act.cancel.mockResolvedValueOnce({ ok: false, code: "PERIOD_CLOSED", detail: { date: "2026-12-26" } }).mockRejectedValueOnce(new Error("offline"));
  const { dialog, error } = opened();
  dialog().reason.onChange("خطأ");
  dialog().onConfirm();
  await tick();
  expect(error()).toBe("الفترة المحاسبية لتاريخ 26/12/2026 مقفلة — يعيد المالك فتحها");
  dialog().onConfirm();
  await tick();
  expect(error()).toBe(ar.errors.network);
  expect([act.refresh.mock.calls.length, dialog().reason.value]).toEqual([0, "خطأ"]);
});

it("a server that never answers: the dialog can say so and be closed", () => {
  expect((opened().dialog() as Dialog & { stall?: object }).stall).toEqual({ message: ar.ui.dialog.stalled });
});
