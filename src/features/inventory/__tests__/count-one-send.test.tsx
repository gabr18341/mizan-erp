import { beforeEach, describe, expect, it, vi } from "vitest";
import { driveForm } from "@/lib/__tests__/form-driver";

// T014-1 follow-up C-5: a line the server has taken is not sent again unless the person changed it since. A second send of the same number is a second count to
// the server: it moves the line's counted_at, and what was sold between the two is taken as sold before the counting (a surplus that is not there).
// The driver draws the sheet only when a test looks at it, so a queued save here runs, as in the browser, before the screen has followed the answer.
const act = vi.hoisted(() => ({ record: vi.fn(), submit: vi.fn(), refresh: vi.fn() }));
vi.mock("next-intl", () => ({ useTranslations: () => Object.assign((k: string, v?: unknown) => (v ? `${k} ${JSON.stringify(v)}` : k), { has: () => true }), useLocale: () => "ar" }));
vi.mock("next/navigation", () => ({ useRouter: () => ({ refresh: act.refresh }) }));
vi.mock("../actions", () => ({ recordCountAction: act.record, countReviewAction: vi.fn(), postCountAction: vi.fn(), submitCountAction: act.submit, cancelCountAction: vi.fn() }));
vi.mock("../components/stock/doc-client", async (real) => ({ ...(await real<object>()), useItemSearch: () => ({ query: "", setQuery: vi.fn(), options: [], byId: vi.fn(), enter: vi.fn(), loading: false }) }));

import { CountSheet } from "../components/stock/CountSheet";

const line = (n: string) => ({ key: `${n}:`, itemId: n, batchId: null, item: n, code: n, batch: null, unit: "u", decimals: 0, counted: null });
const sheet = () => driveForm(<CountSheet companyId="c" fractions={{}} canCount canPost lines={["a", "b", "c"].map(line)}
  count={{ id: "k", number: "CNT-1", status: "in_progress", branchId: "b", warehouseId: "w" }} />, { effects: true });
type Sheet = ReturnType<typeof sheet>;
const box = (f: Sheet, n: string) => f.elements().find((e) => e.props.label === `counted — ${n}`)!.props as { onChange: (v: string) => void; onCommit: () => void; hint?: string; value: string };
const typeIn = (f: Sheet, n: string, v: string) => box(f, n).onChange(v);
const leave = (f: Sheet, n: string) => box(f, n).onCommit();
const button = (f: Sheet) => f.elements().find((e) => e.props.children === "save")!.props as { onClick: () => void; disabled: boolean };
const press = (f: Sheet) => button(f).onClick();
const dialog = (f: Sheet) => f.elements().find((e) => e.props.title === "submitTitle")!.props as { onConfirm: () => void; open: boolean };
const settle = async () => { for (let i = 0; i < 4; i++) await new Promise((r) => setTimeout(r, 0)); };

/** the requests as they left: the lines, and the request id */
const sent = () => act.record.mock.calls.map(([i]) => i.lines.map((l: { itemId: string; countedQty: string }) => `${l.itemId}=${l.countedQty}`).join(","));
const id = (n: number) => act.record.mock.calls[n][0].requestId as string;
// each request waits until the test answers it
let answers: { ok: () => Promise<void>; lost: () => Promise<void>; refused: (code?: string) => Promise<void> }[];
beforeEach(() => {
  vi.resetAllMocks();
  answers = [];
  act.submit.mockResolvedValue({ ok: true, data: {}, warnings: [] });
  act.record.mockImplementation(() => new Promise((give, drop) => {
    answers.push({
      ok: () => { give({ ok: true, data: {}, warnings: [] }); return settle(); },
      lost: () => { drop(new TypeError("offline")); return settle(); },
      refused: (code = "VALIDATION_FAILED") => { give({ ok: false, code, detail: { errors: [{ line: 1, field: "counted_qty", code: "invalid" }] } }); return settle(); },
    });
  }));
});

describe("a line the server has taken is not sent again", () => {
  it.each([["«save» straight from the field", 1], ["Enter, then «save», which leaves the field too", 2]])("%s: one request", async (_, commits) => {
    const f = sheet();
    typeIn(f, "a", "12");
    for (let i = 0; i < commits; i++) leave(f, "a");
    press(f); await settle();
    expect(sent()).toEqual(["a=12"]);
    await answers[0].ok();
    expect(sent()).toEqual(["a=12"]);
    expect(box(f, "a")).toMatchObject({ value: "12", hint: "lineSaved" });
    expect(button(f).disabled).toBe(true);
  });
  it("Enter only, and then a second Enter: one request", async () => {
    const f = sheet();
    typeIn(f, "a", "12"); leave(f, "a"); await settle(); await answers[0].ok();
    leave(f, "a"); await settle();
    expect(sent()).toEqual(["a=12"]);
  });
  it("a double press of «save», drawn or not between the two: one request", async () => {
    const f = sheet();
    typeIn(f, "a", "12");
    const { onClick } = button(f);
    onClick(); onClick(); press(f); await settle(); await answers[0].ok();
    expect(sent()).toEqual(["a=12"]);
  });
  it("«save» first, then the field is left while it is on its way: one request", async () => {
    const f = sheet();
    typeIn(f, "a", "12"); press(f); leave(f, "a"); await settle(); await answers[0].ok();
    expect(sent()).toEqual(["a=12"]);
  });
  it("two lines, one of them taken: «save» carries only the other", async () => {
    const f = sheet();
    typeIn(f, "b", "5"); typeIn(f, "a", "12"); leave(f, "a"); press(f); await settle();
    await answers[0].ok();
    expect(sent()).toEqual(["a=12", "b=5"]);
    expect(id(1)).not.toBe(id(0));
    await answers[1].ok();
    expect(sent()).toHaveLength(2);
    expect(button(f).disabled).toBe(true);
  });
  it("«send for review» right after leaving the field: the line goes once, then the count", async () => {
    const f = sheet();
    typeIn(f, "a", "12"); leave(f, "a"); dialog(f).onConfirm(); await settle();
    expect(act.submit).not.toHaveBeenCalled();
    await answers[0].ok();
    expect(sent()).toEqual(["a=12"]);
    expect(act.submit).toHaveBeenCalledTimes(1);
  });
});

describe("a lost answer", () => {
  it.each([["«save» straight from the field", 1], ["Enter, then «save»", 2]])("%s: sent again with the same request id, and once taken, no more", async (_, commits) => {
    const f = sheet();
    typeIn(f, "a", "12");
    for (let i = 0; i < commits; i++) leave(f, "a");
    press(f); await settle(); await answers[0].lost();
    expect(sent()).toEqual(["a=12", "a=12"]);
    expect(id(1)).toBe(id(0));
    await answers[1].ok();
    expect(sent()).toHaveLength(2);
  });
  it("with another line not sent yet: the lost one goes again alone, under its id, and the other in a call of its own", async () => {
    const f = sheet();
    typeIn(f, "a", "12"); leave(f, "a"); await settle(); await answers[0].lost();
    typeIn(f, "b", "5"); press(f); await settle(); await answers[1].ok(); await answers[2]?.ok();
    expect(sent()).toEqual(["a=12", "a=12", "b=5"]);
    expect([id(1) === id(0), id(2) === id(0)]).toEqual([true, false]);
  });
  it("of two lines, and one of them is counted again: the call goes again as it was, then the new number, so the other keeps its moment", async () => {
    const f = sheet();
    typeIn(f, "a", "12"); typeIn(f, "b", "5"); press(f); await settle(); await answers[0].lost();
    typeIn(f, "a", "13"); leave(f, "a"); await settle(); await answers[1].ok(); await answers[2]?.ok();
    expect(sent()).toEqual(["a=12,b=5", "a=12,b=5", "a=13"]);
    expect([id(1) === id(0), id(2) === id(0)]).toEqual([true, false]);
    expect(box(f, "a").value).toBe("13");
    expect(button(f).disabled).toBe(true);
  });
  it("and the number typed again: a new count, under a new id, without the old number", async () => {
    const f = sheet();
    typeIn(f, "a", "12"); leave(f, "a"); await settle(); await answers[0].lost();
    typeIn(f, "a", "13"); leave(f, "a"); await settle(); await answers[1].ok();
    expect(sent()).toEqual(["a=12", "a=13"]);
    expect(id(1)).not.toBe(id(0));
  });
  it("then refused for the session: it may still have been taken, so its id stays", async () => {
    const f = sheet();
    typeIn(f, "a", "12"); leave(f, "a"); await settle(); await answers[0].lost();
    leave(f, "a"); await settle(); await answers[1].refused("NOT_AUTHENTICATED");
    typeIn(f, "b", "5"); press(f); await settle(); await answers[2].ok(); await answers[3]?.ok();
    expect(sent()).toEqual(["a=12", "a=12", "a=12", "b=5"]);
    expect(new Set([id(0), id(1), id(2)]).size).toBe(1);
  });
});

describe("a line changed while its save is on its way", () => {
  it("is sent once more, with the new number only", async () => {
    const f = sheet();
    typeIn(f, "a", "12"); leave(f, "a"); await settle();
    typeIn(f, "a", "13"); leave(f, "a"); press(f); await settle(); await answers[0].ok(); await answers[1].ok();
    expect(sent()).toEqual(["a=12", "a=13"]);
    expect(id(1)).not.toBe(id(0));
    expect(box(f, "a").value).toBe("13");
  });
  it("and back to the same number: counted again, so sent again as a count of its own (T014)", async () => {
    const f = sheet();
    typeIn(f, "a", "12"); leave(f, "a"); await settle();
    typeIn(f, "a", "1"); typeIn(f, "a", "12"); leave(f, "a"); press(f); await settle(); await answers[0].ok(); await answers[1]?.ok();
    expect(sent()).toEqual(["a=12", "a=12"]);
    expect(id(1)).not.toBe(id(0));
    expect(button(f).disabled).toBe(true);
  });
});

describe("a refused call", () => {
  it("of two lines: the corrected one and the other go together, and the refused number is not sent again", async () => {
    const f = sheet();
    typeIn(f, "a", "12"); typeIn(f, "b", "5"); press(f); await settle(); await answers[0].refused();
    typeIn(f, "a", "13"); press(f); await settle(); await answers[1].ok();
    expect(sent()).toEqual(["a=12,b=5", "a=13,b=5"]);
    expect(id(1)).not.toBe(id(0));
  });
});

describe("«send for review» never goes with a line not taken", () => {
  it.each([["lost", (n: number) => answers[n].lost()], ["refused", (n: number) => answers[n].refused()]])("the line was %s, and again when it was sent for the review", async (_, fail) => {
    const f = sheet();
    typeIn(f, "a", "12"); leave(f, "a"); dialog(f).onConfirm(); await settle();
    await fail(0); await fail(1);
    expect(sent()).toHaveLength(2);
    expect(act.submit).not.toHaveBeenCalled();
    expect(button(f).disabled).toBe(false);
  });
  it("typed while the last save was on its way (a slow save lets the dialog be closed): it stops and says so", async () => {
    const f = sheet();
    typeIn(f, "a", "12"); dialog(f).onConfirm(); await settle();
    typeIn(f, "b", "5"); await answers[0].ok();
    expect(act.submit).not.toHaveBeenCalled();
    expect(f.elements().some((e) => e.props.error === 'unsaved {"count":1}')).toBe(true);
    dialog(f).onConfirm(); await settle(); await answers[1].ok();
    expect(sent()).toEqual(["a=12", "b=5"]);
    expect(act.submit).toHaveBeenCalledTimes(1);
  });
});
