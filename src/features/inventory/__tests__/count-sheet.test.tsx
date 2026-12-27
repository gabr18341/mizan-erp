import { beforeEach, describe, expect, it, vi } from "vitest";
import { driveForm } from "@/lib/__tests__/form-driver";

// The count sheet (T014): the moment of a save is the moment of the count, so a line saves itself when it is left, one save after another, and a number typed again is a new save.
const act = vi.hoisted(() => ({ record: vi.fn(), review: vi.fn(), post: vi.fn(), submit: vi.fn(), refresh: vi.fn() }));
vi.mock("next-intl", () => ({ useTranslations: () => Object.assign((k: string, v?: unknown) => (v ? `${k} ${JSON.stringify(v)}` : k), { has: () => true }), useLocale: () => "ar" }));
vi.mock("next/navigation", () => ({ useRouter: () => ({ refresh: act.refresh }) }));
vi.mock("../actions", () => ({ recordCountAction: act.record, countReviewAction: act.review, postCountAction: act.post, submitCountAction: act.submit, cancelCountAction: vi.fn() }));
vi.mock("../components/stock/doc-client", async (real) => ({ ...(await real<object>()), useItemSearch: () => ({ query: "", setQuery: vi.fn(), options: [], byId: vi.fn(), enter: vi.fn(), loading: false }) }));

import { CountSheet } from "../components/stock/CountSheet";
import { TillWarnings } from "../components/stock/TillWarnings";

const line = (n: string, counted: string | null = null) => ({ key: `${n}:`, itemId: n, batchId: null, item: n, code: n, batch: null, unit: "u", decimals: 0, counted });
const sheet = (status: "in_progress" | "submitted", more: object = {}) => driveForm(<CountSheet companyId="c" fractions={{}} canCount canPost lines={[line("a", "100"), line("b")]}
  count={{ id: "k", number: "CNT-1", status, branchId: "b", warehouseId: "w" }} {...more} />, { effects: true });
type Sheet = ReturnType<typeof sheet>;
const box = (f: Sheet, n: string) => f.elements().find((e) => e.props.label === `counted — ${n}`)!.props as { onChange: (v: string) => void; onCommit: () => void; hint?: string; value: string };
const settle = () => new Promise((r) => setTimeout(r, 0));
const type = async (f: Sheet, n: string, v: string) => { box(f, n).onChange(v); box(f, n).onCommit(); await settle(); };
const sent = () => act.record.mock.calls.map(([i]) => [i.lines.map((l: { itemId: string; countedQty: string }) => `${l.itemId}=${l.countedQty}`).join(","), i.requestId] as const);
beforeEach(() => { vi.resetAllMocks(); act.record.mockResolvedValue({ ok: true, data: {}, warnings: [] }); });

describe("each line saves itself", () => {
  it("when it is left: that line alone; leaving it untouched sends nothing", async () => {
    const f = sheet("in_progress");
    box(f, "a").onCommit(); await settle();
    expect(act.record).not.toHaveBeenCalled();
    await type(f, "b", "7");
    expect(sent().map((x) => x[0])).toEqual(["b=7"]);
    expect(box(f, "b")).toMatchObject({ value: "7", hint: "lineSaved" });
    // Enter, then the field is left: one save
    box(f, "b").onCommit(); await settle();
    expect(act.record).toHaveBeenCalledTimes(1);
  });
  it("98, 97, 98 are three saves with three ids, and the same number typed again is a fourth", async () => {
    const f = sheet("in_progress");
    for (const v of ["98", "97", "98"]) await type(f, "a", v);
    box(f, "a").onChange("9"); await type(f, "a", "98");
    expect(sent().map((x) => x[0])).toEqual(["a=98", "a=97", "a=98", "a=98"]);
    expect(new Set(sent().map((x) => x[1])).size).toBe(4);
  });
  it("a lost answer: the number stays typed, and saving it again repeats the same call", async () => {
    const f = sheet("in_progress");
    act.record.mockRejectedValueOnce(new TypeError("offline"));
    await type(f, "a", "98");
    expect(box(f, "a").value).toBe("98");
    box(f, "a").onCommit(); await settle();
    expect(sent()[1]).toEqual(sent()[0]);
  });
  it("one after another: the second waits for the first, and a refused number is not sent", async () => {
    const f = sheet("in_progress");
    let first: (v: unknown) => void = () => {};
    act.record.mockImplementationOnce(() => new Promise((r) => { first = r; }));
    await type(f, "a", "98"); await type(f, "b", "5");
    expect(sent().map((x) => x[0])).toEqual(["a=98"]);
    expect(box(f, "a").hint).toBe("lineSaving");
    first({ ok: true, data: {}, warnings: [] }); await settle(); await settle();
    expect(sent().map((x) => x[0])).toEqual(["a=98", "b=5"]);
    await type(f, "b", "1,5");
    expect(act.record).toHaveBeenCalledTimes(2);
  });
  it("sending for review waits for the line on its way, and stops if it was refused", async () => {
    const f = sheet("in_progress");
    act.record.mockResolvedValue({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ line: 1, field: "counted_qty", code: "invalid" }] } });
    box(f, "b").onChange("5"); box(f, "b").onCommit();
    const dialog = () => f.elements().find((e) => e.props.title === "submitTitle")!.props as { onConfirm: () => void };
    dialog().onConfirm(); await settle(); await settle(); await settle();
    expect(act.submit).not.toHaveBeenCalled();
    act.record.mockResolvedValue({ ok: true, data: {}, warnings: [] }); act.submit.mockResolvedValue({ ok: true, data: {}, warnings: [] });
    dialog().onConfirm(); await settle(); await settle(); await settle();
    expect(act.submit).toHaveBeenCalledTimes(1);
  });
});

describe("before the post", () => {
  it("the tills are read again when posting is asked, and said in the dialog, before anything is posted", async () => {
    const tills = [{ code: "TILL_NOT_SYNCED", tills: [{ code: "MAIN1", name: "ك", lastSyncAt: null }] }];
    act.review.mockResolvedValue({ ok: true, data: { lines: [{ lineId: "l", diffQty: "-2" }], warnings: tills }, warnings: [] });
    const f = sheet("submitted", { expected: { l: "-2" } });
    const shown = () => f.elements().filter((e) => e.type === TillWarnings).map((e) => (e.props as { warnings: unknown }).warnings);
    expect(shown()).toEqual([[], []]);
    (f.elements().find((e) => e.props.children === "post")!.props.onClick as () => void)(); await settle();
    expect(act.review).toHaveBeenCalledWith({ companyId: "c", countId: "k" });
    expect(shown()).toEqual([tills, tills]); // on the page and in the dialog
    expect(f.elements().find((e) => e.props.title === "postTitle")!.props.open).toBe(true);
    expect(act.post).not.toHaveBeenCalled();
  });
  it("only what was confirmed is posted: read once more, and if a difference or a till changed since, the dialog says so and asks again", async () => {
    const at = (diffQty: string, warnings: unknown[] = []) => ({ ok: true, data: { lines: [{ lineId: "l", diffQty }], warnings }, warnings: [] });
    act.post.mockResolvedValue({ ok: true, data: { adjusted: 1 }, warnings: [] });
    const f = sheet("submitted", { expected: { l: "-2" } });
    const dialog = () => f.elements().find((e) => e.props.title === "postTitle")!.props as { open: boolean; onConfirm: () => void };
    const says = (text: string) => f.elements().some((e) => typeof e.props.children === "string" && e.props.children.startsWith(text));
    act.review.mockResolvedValueOnce(at("-2")).mockResolvedValueOnce(at("-4")).mockResolvedValueOnce(at("-4", [{ code: "TILL_SALES_WAITING", count: 1, numbers: [] }]));
    (f.elements().find((e) => e.props.children === "post")!.props.onClick as () => void)(); await settle();
    dialog().onConfirm(); await settle();
    expect(says("diffsChanged")).toBe(true);
    dialog().onConfirm(); await settle();
    expect(act.post).not.toHaveBeenCalled();
    expect(dialog().open).toBe(true);
    act.review.mockResolvedValue(at("-4", [{ code: "TILL_SALES_WAITING", count: 1, numbers: [] }]));
    dialog().onConfirm(); await settle();
    expect(act.post).toHaveBeenCalledTimes(1);
  });
});
