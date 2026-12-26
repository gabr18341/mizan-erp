import { MutationObserver, onlineManager, QueryClient } from "@tanstack/react-query";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { ReactElement } from "react";

// T009 review: the network drops while a picture is being saved. The field comes back on, the reason is said, and the picture made small is sent again by a button.
const act = vi.hoisted(() => ({ set: vi.fn(), refresh: vi.fn(), options: [] as unknown[], pending: false, error: null as string | null }));
vi.mock("next-intl", () => ({ useTranslations: () => Object.assign((k: string) => k, { has: () => true, raw: (k: string) => k }), useLocale: () => "ar" }));
vi.mock("next/navigation", () => ({ useRouter: () => ({ refresh: act.refresh }) }));
vi.mock("@/lib/actions/post-form", () => ({ postForm: (_url: string, body: unknown, ms: number) => act.set(body, ms) }));
vi.mock("../components/shrink-image", () => ({ shrinkImage: async () => ({ image: new Blob(["image"]), thumb: new Blob(["thumb"]) }) }));
vi.mock("@/lib/hooks/useActionForm", () => ({ useActionForm: (f: (i: unknown) => Promise<unknown>, o: unknown) => {
  act.options.push(o);
  return { pending: act.pending, error: act.error, submit: async (i: unknown) => { try { const r = await f(i); act.error = null; return r; } catch { act.error = "network"; return undefined; } } };
} }));

import { driveForm } from "@/lib/__tests__/form-driver";
import { ErrorAlert } from "@/components/ui/Alert";
import { ItemImageEditor } from "../components/ItemImageEditor";

const editor = () => {
  const f = driveForm(<ItemImageEditor companyId="c" itemId="i" has={false} />);
  const field = () => f.elements().find((e) => "onFile" in e.props)!.props as { onFile: (f: File) => void; disabled: boolean };
  const alert = () => f.elements().find((e) => e.type === ErrorAlert && e.props.error)?.props as { error: string; action?: ReactElement<{ onClick: () => void; children: string }> } | undefined;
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
    expect(e.alert()).toMatchObject({ error: "network" });
    expect(e.alert()!.action!.props.children).toBe("again");
    e.alert()!.action!.props.onClick();
    await settled();
    expect(act.set.mock.calls[1][0]).toBe(act.set.mock.calls[0][0]);
    expect(e.alert()).toBeUndefined();
    expect(act.refresh).toHaveBeenCalledTimes(1);
    expect(act.options[0]).toEqual({ failOffline: true });
    expect(act.set.mock.calls[0][1]).toBe(60_000); // ended after a minute (post-form.test.ts)
  });
  it("a refusal of the server is said, and not offered again as it is", async () => {
    act.set.mockResolvedValue({ ok: false, code: "INSUFFICIENT_PERMISSION" });
    const e = editor();
    e.field().onFile(new File(["x"], "x.png"));
    await settled();
    act.error = "refused";
    expect(e.alert()).toMatchObject({ error: "refused", action: undefined });
  });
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
