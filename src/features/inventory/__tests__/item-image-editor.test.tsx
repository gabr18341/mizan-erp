import { MutationObserver, onlineManager, QueryClient } from "@tanstack/react-query";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { ReactElement } from "react";

// T009 review: the network drops while a picture is being saved. The field comes back on, the reason is said, and the picture made small is sent again by a button.
const act = vi.hoisted(() => ({ set: vi.fn(), refresh: vi.fn(), options: [] as unknown[], pending: false, error: null as string | null }));
vi.mock("next-intl", () => ({ useTranslations: () => Object.assign((k: string) => k, { has: () => true, raw: (k: string) => k }), useLocale: () => "ar" }));
vi.mock("next/navigation", () => ({ useRouter: () => ({ refresh: act.refresh }) }));
vi.mock("@/features/inventory/actions", () => ({ setItemImageAction: act.set, removeItemImageAction: vi.fn() }));
vi.mock("../components/shrink-image", () => ({ shrinkImage: async () => ({ image: new Blob(["image"]), thumb: new Blob(["thumb"]) }) }));
vi.mock("@/lib/hooks/useActionForm", () => ({ useActionForm: (f: (i: unknown) => Promise<unknown>, o: unknown) => {
  act.options.push(o);
  return { pending: act.pending, error: act.error, submit: async (i: unknown) => { try { const r = await f(i); act.error = null; return r; } catch { act.error = "network"; return undefined; } } };
} }));

import { withTimeout } from "@/lib/actions/with-timeout";
import { driveForm } from "@/lib/__tests__/form-driver";
import { ItemImageEditor } from "../components/ItemImageEditor";

const editor = () => {
  const f = driveForm(<ItemImageEditor companyId="c" itemId="i" has={false} />);
  const field = () => f.elements().find((e) => "onFile" in e.props)!.props as { onFile: (f: File) => void; disabled: boolean };
  const alert = () => f.elements().find((e) => e.props.tone === "error")?.props as { children: string; action?: ReactElement<{ onClick: () => void; children: string }> } | undefined;
  return { field, alert, elements: f.elements };
};
const settled = () => new Promise((r) => setTimeout(r, 0));
beforeEach(() => { vi.clearAllMocks(); act.error = null; act.options = []; });
afterEach(() => vi.useRealTimers());

describe("a picture saved while the network drops", () => {
  it("says so, leaves the field on, and sends the same picture again", async () => {
    act.set.mockRejectedValueOnce(new TypeError("Failed to fetch")).mockResolvedValueOnce({ ok: true, data: null, warnings: [] });
    const e = editor();
    e.field().onFile(new File(["x"], "x.png"));
    await settled();
    expect(e.field().disabled).toBe(false);
    expect(e.alert()).toMatchObject({ children: "network" });
    expect(e.alert()!.action!.props.children).toBe("again");
    e.alert()!.action!.props.onClick();
    await settled();
    expect(act.set.mock.calls[1][0]).toBe(act.set.mock.calls[0][0]);
    expect(e.alert()).toBeUndefined();
    expect(act.refresh).toHaveBeenCalledTimes(1);
    expect(act.options[0]).toEqual({ failOffline: true });
  });
  it("a server that never answers: after a minute the field is on again and the picture is offered again", async () => {
    vi.useFakeTimers();
    act.set.mockReturnValue(new Promise(() => {}));
    const e = editor();
    e.field().onFile(new File(["x"], "x.png"));
    await vi.advanceTimersByTimeAsync(59_000);
    expect(act.set).toHaveBeenCalledTimes(1);
    expect(e.alert()).toBeUndefined();
    await vi.advanceTimersByTimeAsync(1_000);
    expect(e.alert()).toMatchObject({ children: "network" });
    expect(e.alert()!.action!.props.children).toBe("again");
    expect(e.field().disabled).toBe(false);
  });
  it("a refusal of the server is said, and not offered again as it is", async () => {
    act.set.mockResolvedValue({ ok: false, code: "INSUFFICIENT_PERMISSION" });
    const e = editor();
    e.field().onFile(new File(["x"], "x.png"));
    await settled();
    act.error = "refused";
    expect(e.alert()).toMatchObject({ children: "refused", action: undefined });
  });
});

it("a request that never answers ends after its minute; one that answers is passed on", async () => {
  vi.useFakeTimers();
  const lost = withTimeout(() => new Promise<never>(() => {}), 60_000)("x");
  const said = expect(lost).rejects.toThrow("TIMEOUT");
  await vi.advanceTimersByTimeAsync(60_000);
  await said;
  await expect(withTimeout(async (n: number) => n + 1, 60_000)(1)).resolves.toBe(2);
  expect(vi.getTimerCount()).toBe(0);
});

it("what the option changes, on the library itself: offline a mutation waits without a word; with it, it fails at once", async () => {
  onlineManager.setOnline(false);
  try {
    const run = (networkMode?: "always") => {
      const o = new MutationObserver(new QueryClient(), { mutationFn: async () => { throw new TypeError("Failed to fetch"); }, networkMode });
      o.mutate().catch(() => {});
      return o;
    };
    const [waits, fails] = [run(), run("always")];
    await settled();
    expect([waits.getCurrentResult().status, waits.getCurrentResult().isPaused, fails.getCurrentResult().status]).toEqual(["pending", true, "error"]);
  } finally { onlineManager.setOnline(true); }
});
