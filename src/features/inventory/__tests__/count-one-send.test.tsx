import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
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

const line = (n: string, counted: string | null = null) => ({ key: `${n}:`, itemId: n, batchId: null, item: n, code: n, batch: null, unit: "u", decimals: 0, counted });
const sheet = (counted: Record<string, string> = {}, items = ["a", "b", "c"]) => driveForm(<CountSheet companyId="c" fractions={{}} canCount canPost lines={items.map((n) => line(n, counted[n]))}
  count={{ id: "k", number: "CNT-1", status: "in_progress", branchId: "b", warehouseId: "w" }} />, { effects: true });
type Sheet = ReturnType<typeof sheet>;
const box = (f: Sheet, n: string) => f.elements().find((e) => e.props.label === `counted — ${n}`)!.props as { onChange: (v: string) => void; onCommit: () => void; hint?: string; value: string };
const typeIn = (f: Sheet, n: string, v: string) => box(f, n).onChange(v);
const leave = (f: Sheet, n: string) => box(f, n).onCommit();
const button = (f: Sheet) => f.elements().find((e) => e.props.children === "save")!.props as { onClick: () => void; disabled: boolean };
const press = (f: Sheet) => button(f).onClick();
const dialog = (f: Sheet) => f.elements().find((e) => e.props.title === "submitTitle")!.props as { onConfirm: () => void; open: boolean; pending: boolean; confirmDisabled: boolean };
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

// A recorded count cannot be cleared: stock_count_record refuses an empty quantity (counted_qty, required). So a field left blank shows again what the server holds.
const shown = (f: Sheet) => Object.fromEntries(["a", "b", "c"].map((n) => [n, box(f, n).value]));
const unsaid = (f: Sheet) => f.elements().map((e) => e.props.children).find((c) => typeof c === "string" && c.startsWith("unsaved "));

describe("a field left blank shows what the server holds", () => {
  it("a number saved before: shown again when the field is left, with the reason; nothing is sent, and the review gets what is on the screen", async () => {
    const f = sheet({ a: "9" });
    typeIn(f, "a", "");
    expect(box(f, "a").value).toBe(""); // still being typed in
    expect(unsaid(f)).toBe('unsaved {"count":1}');
    leave(f, "a"); await settle();
    expect(box(f, "a")).toMatchObject({ value: "9", hint: "lineKept" });
    expect(sent()).toEqual([]);
    expect(button(f).disabled).toBe(true);
    // and the dialog of the review names it
    expect(f.elements().some((e) => e.props.children === 'keptItems {"items":"a"}')).toBe(true);
    dialog(f).onConfirm(); await settle();
    expect(act.submit).toHaveBeenCalledTimes(1);
  });
  it("a number saved by this page a moment ago, and one whose save is still on its way", async () => {
    const f = sheet();
    typeIn(f, "a", "12"); leave(f, "a"); await settle(); await answers[0].ok();
    typeIn(f, "a", ""); leave(f, "a"); await settle();
    expect(box(f, "a")).toMatchObject({ value: "12", hint: "lineKept" });
    typeIn(f, "b", "5"); leave(f, "b"); await settle();
    typeIn(f, "b", ""); leave(f, "b"); await settle();
    expect(box(f, "b").value).toBe(""); // not known yet
    await answers[1].ok();
    expect(box(f, "b")).toMatchObject({ value: "5", hint: "lineKept" });
    expect(sent()).toEqual(["a=12", "b=5"]);
  });
  it("the reason goes when a number is typed: a real zero is a count, sent and kept as 0", async () => {
    const f = sheet({ a: "9" });
    typeIn(f, "a", ""); leave(f, "a"); await settle();
    typeIn(f, "a", "0");
    expect(box(f, "a").hint).toBeUndefined();
    leave(f, "a"); await settle(); await answers[0].ok();
    expect(sent()).toEqual(["a=0"]);
    expect(box(f, "a")).toMatchObject({ value: "0", hint: "lineSaved" });
    typeIn(f, "a", ""); leave(f, "a"); await settle();
    expect(box(f, "a").value).toBe("0");
  });
  it("a line never counted stays blank and does not hold the review", async () => {
    const f = sheet();
    typeIn(f, "a", "5"); typeIn(f, "a", " "); leave(f, "a"); await settle();
    expect(box(f, "a").hint).toBe("notCounted");
    dialog(f).onConfirm(); await settle();
    expect(sent()).toEqual([]);
    expect(act.submit).toHaveBeenCalledTimes(1);
  });
  it("blank, and its field never left (the line was hidden): «save» shows the number again, and the review goes with it", async () => {
    const f = sheet({ a: "9" });
    typeIn(f, "a", "");
    expect(button(f).disabled).toBe(false);
    press(f); await settle();
    expect(box(f, "a").value).toBe("9");
    typeIn(f, "a", ""); dialog(f).onConfirm(); await settle();
    expect(box(f, "a").value).toBe("9");
    expect(sent()).toEqual([]);
    expect(act.submit).not.toHaveBeenCalled(); // confirmed as blank: asked again with its number
    dialog(f).onConfirm(); await settle();
    expect(act.submit).toHaveBeenCalledTimes(1);
  });
  it("of a lost call of two lines: the call goes again as it was, and its number is shown again", async () => {
    const f = sheet();
    typeIn(f, "a", "7"); typeIn(f, "b", "8"); press(f); await settle(); await answers[0].lost();
    typeIn(f, "a", ""); press(f); await settle(); await answers[1].ok();
    expect(sent()).toEqual(["a=7,b=8", "a=7,b=8"]);
    expect(id(1)).toBe(id(0));
    expect(shown(f)).toEqual({ a: "7", b: "8", c: "" });
    expect(box(f, "a").hint).toBe("lineKept");
    expect(button(f).disabled).toBe(true);
  });
  it("of a lost call of its own: nobody knows if it was taken, so the review waits for it; once taken its number is shown", async () => {
    const f = sheet();
    typeIn(f, "a", "7"); leave(f, "a"); await settle(); await answers[0].lost();
    typeIn(f, "a", ""); leave(f, "a"); await settle(); await answers[1].lost();
    expect(box(f, "a").value).toBe("");
    expect(unsaid(f)).toBe('unsaved {"count":1}');
    dialog(f).onConfirm(); await settle(); await answers[2].lost();
    expect(act.submit).not.toHaveBeenCalled();
    dialog(f).onConfirm(); await settle(); await answers[3].ok();
    expect(new Set([0, 1, 2, 3].map(id)).size).toBe(1);
    expect(shown(f).a).toBe("7");
    expect(act.submit).not.toHaveBeenCalled(); // confirmed as blank: asked again with its number
    dialog(f).onConfirm(); await settle();
    expect(act.submit).toHaveBeenCalledTimes(1);
  });
  it("cleared only to type another number: the lost number does not go again", async () => {
    const f = sheet();
    typeIn(f, "a", "7"); leave(f, "a"); await settle(); await answers[0].lost();
    typeIn(f, "a", ""); typeIn(f, "a", "8"); leave(f, "a"); await settle(); await answers[1].ok();
    expect(sent()).toEqual(["a=7", "a=8"]);
  });
  it("lost, another number typed and refused, then cleared: the server may hold the first, so it goes again and is shown", async () => {
    const f = sheet();
    typeIn(f, "a", "7"); leave(f, "a"); await settle(); await answers[0].lost();
    typeIn(f, "a", "8"); leave(f, "a"); await settle(); await answers[1].refused();
    typeIn(f, "a", ""); leave(f, "a"); await settle(); await answers[2].ok();
    expect(sent()).toEqual(["a=7", "a=8", "a=7"]);
    expect(id(2)).toBe(id(0));
    expect(shown(f).a).toBe("7");
  });
  it("lost, then cleared, then refused for another reason: still not known, so the review waits", async () => {
    const f = sheet();
    typeIn(f, "a", "7"); leave(f, "a"); await settle(); await answers[0].lost();
    typeIn(f, "a", ""); leave(f, "a"); await settle(); await answers[1].refused("UNKNOWN");
    expect(unsaid(f)).toBe('unsaved {"count":1}');
    dialog(f).onConfirm(); await settle(); await answers[2].refused("UNKNOWN");
    expect(act.submit).not.toHaveBeenCalled();
  });
  it("lost, then another number taken, then cleared: the taken one is shown, and the lost one never goes again", async () => {
    const f = sheet();
    typeIn(f, "a", "7"); leave(f, "a"); await settle(); await answers[0].lost();
    typeIn(f, "a", "8"); leave(f, "a"); await settle(); await answers[1].ok();
    typeIn(f, "a", ""); leave(f, "a"); await settle();
    expect(sent()).toEqual(["a=7", "a=8"]);
    expect(shown(f).a).toBe("8");
  });
  it("a lost call of two lines, both typed again, then one cleared: the old numbers go before the new one, never over it", async () => {
    const f = sheet();
    typeIn(f, "a", "7"); typeIn(f, "b", "8"); press(f); await settle(); await answers[0].lost();
    typeIn(f, "a", "1"); typeIn(f, "b", "2"); leave(f, "a"); await settle(); await answers[1].ok(); await answers[2]?.ok();
    typeIn(f, "b", ""); leave(f, "b"); await settle(); await answers[3]?.ok();
    expect(sent()).toEqual(["a=7,b=8", "a=7,b=8", "a=1"]);
    expect(shown(f)).toEqual({ a: "1", b: "8", c: "" });
  });
});

// The confirmation is for what the dialog showed. The saves it waits for may bring a cleared number back: then nothing is sent, and it is asked again (fix round 2, C1).
describe("«send for review» sends only what was confirmed", () => {
  const askAgain = (f: Sheet) => f.elements().map((e) => e.props.children).find((c) => typeof c === "string" && c.startsWith("confirmAgain "));
  const cases: [string, () => Promise<{ f: Sheet; held: number }>, string, Record<string, string>][] = [
    ["a number whose answer was lost, then cleared", async () => {
      const f = sheet();
      typeIn(f, "a", "12"); leave(f, "a"); await settle(); await answers[0].lost(); typeIn(f, "a", ""); leave(f, "a");
      return { f, held: 1 };
    }, "a", { a: "12", b: "", c: "" }],
    ["a lost call of two lines, one of them cleared", async () => {
      const f = sheet();
      typeIn(f, "a", "7"); typeIn(f, "b", "8"); press(f); await settle(); await answers[0].lost(); typeIn(f, "a", ""); leave(f, "a");
      return { f, held: 1 };
    }, "a", { a: "7", b: "8", c: "" }],
    ["a number cleared while its own save is on its way", async () => {
      const f = sheet();
      typeIn(f, "a", "12"); leave(f, "a"); await settle(); typeIn(f, "a", ""); leave(f, "a");
      return { f, held: 0 };
    }, "a", { a: "12", b: "", c: "" }],
    ["a recorded number cleared while the save of another line is slow", async () => {
      const f = sheet({ a: "9" });
      typeIn(f, "b", "5"); leave(f, "b"); await settle(); typeIn(f, "a", ""); leave(f, "a");
      return { f, held: 0 };
    }, "a", { a: "9", b: "5", c: "" }],
  ];
  it.each(cases)("%s: confirmed before the answer, it is asked again with the line named; the second confirmation sends what is shown", async (_, prepare, named, end) => {
    const { f, held } = await prepare();
    expect(dialog(f).confirmDisabled).toBe(true); // off while a line is not known; were it pressed all the same:
    dialog(f).onConfirm(); await settle(); await answers[held].ok();
    expect(act.submit).not.toHaveBeenCalled();
    expect(dialog(f)).toMatchObject({ open: true, confirmDisabled: false });
    expect(askAgain(f)).toBe(`confirmAgain {"items":"${named}"}`);
    expect(shown(f)).toEqual(end);
    dialog(f).onConfirm(); await settle();
    expect(act.submit).toHaveBeenCalledTimes(1);
    expect(askAgain(f)).toBeUndefined();
  });
  it("opened from the sheet with a line not saved: the dialog saves it, waits, and one confirmation is enough", async () => {
    const f = sheet();
    typeIn(f, "a", "12");
    (f.elements().find((e) => e.props.children === "submit" && "data-saves" in e.props)!.props.onClick as () => void)(); await settle();
    expect(dialog(f)).toMatchObject({ open: true, confirmDisabled: true });
    expect(f.elements().some((e) => e.props.children === "submitWaiting")).toBe(true);
    await answers[0].ok();
    expect(dialog(f)).toMatchObject({ open: true, confirmDisabled: false });
    dialog(f).onConfirm(); await settle();
    expect(sent()).toEqual(["a=12"]);
    expect(act.submit).toHaveBeenCalledTimes(1);
  });
  it("opened with a line that cannot be saved now: it closes, and the reason is on the sheet", async () => {
    const f = sheet();
    typeIn(f, "a", "12");
    (f.elements().find((e) => e.props.children === "submit" && "data-saves" in e.props)!.props.onClick as () => void)(); await settle(); await answers[0].lost();
    expect(dialog(f).open).toBe(false);
    expect(f.elements().some((e) => "refusal" in e.props && e.props.error)).toBe(true);
  });
  it("another number typed after the confirmation (a stalled dialog closed): asked again", async () => {
    const f = sheet();
    typeIn(f, "a", "12"); dialog(f).onConfirm(); await settle();
    typeIn(f, "a", "13"); leave(f, "a"); await answers[0].ok(); await answers[1]?.ok();
    expect(act.submit).not.toHaveBeenCalled();
    expect(shown(f).a).toBe("13");
  });
});

describe("the field someone is in", () => {
  afterEach(() => { vi.unstubAllGlobals(); });
  /** Puts the person in the field of a line, as the browser would: the sheet asks its box whether it holds the focus. */
  const enter = (f: Sheet, n: string) => {
    const cell = f.elements().find((e) => typeof e.props.ref === "function" && (e.props.children as { props?: { label?: string } })?.props?.label === `counted — ${n}`)!;
    let inside = true;
    vi.stubGlobal("document", { activeElement: { blur: () => { inside = false; leave(f, n); } } });
    (cell.props.ref as (el: unknown) => void)({ contains: () => inside });
    return { out: () => { inside = false; leave(f, n); } };
  };
  it("is never filled: the number comes back when he leaves it blank", async () => {
    const f = sheet({ a: "9" });
    typeIn(f, "b", "5"); leave(f, "b"); await settle();
    const at = enter(f, "a");
    typeIn(f, "a", ""); press(f);
    const back = enter(f, "a"); // «save» took him out of it, and he went in again
    await answers[0].ok();
    expect(box(f, "a").value).toBe("");
    void at; back.out(); await settle();
    expect(box(f, "a").value).toBe("9");
  });
  it("is left by «save», also where a button takes no focus: its line goes by itself, before the sheet", async () => {
    const f = sheet();
    typeIn(f, "b", "5"); typeIn(f, "a", "12");
    enter(f, "a"); press(f); await settle(); await answers[0].ok(); await answers[1].ok();
    expect(sent()).toEqual(["a=12", "b=5"]);
  });
});

describe("the queue", () => {
  it("the third refusal that says nothing of the call asks for the page to be loaded again", async () => {
    const f = sheet();
    const error = () => f.elements().find((e) => "refusal" in e.props && e.props.error)!.props.error as string;
    typeIn(f, "a", "7"); typeIn(f, "b", "8");
    for (const n of [0, 1, 2]) {
      press(f); await settle(); await answers[n].refused("UNKNOWN");
      expect(error().includes("refusedAgain")).toBe(n === 2);
    }
    expect(new Set([0, 1, 2].map(id)).size).toBe(1);
  });
  it("a number being typed when its save's turn comes is not sent half typed", async () => {
    const f = sheet();
    typeIn(f, "b", "5"); leave(f, "b"); await settle();
    typeIn(f, "a", "12"); leave(f, "a"); typeIn(f, "a", "1");
    await answers[0].ok();
    expect(sent()).toEqual(["b=5"]);
    typeIn(f, "a", "13"); leave(f, "a"); await settle();
    expect(sent()).toEqual(["b=5", "a=13"]);
  });
  it("over 500 lines, two calls: a line of the second typed again while the first is on its way keeps its new number, and the second is kept as lost only once sent", async () => {
    const items = Array.from({ length: 501 }, (_, i) => `i${i}`);
    const f = sheet({}, items);
    // the sheet draws 100 lines at a time: found by its search, as a person would
    const find = (n: string) => (f.elements().find((e) => e.props.label === "find")!.props.onChange as (e: unknown) => void)({ target: { value: n } });
    for (const n of items) { find(n); typeIn(f, n, "1"); }
    press(f); await settle();
    typeIn(f, "i500", "2"); await answers[0].ok(); await answers[1].ok();
    expect([sent()[0].split(",").length, sent()[1]]).toEqual([500, "i500=1"]);
    expect(box(f, "i500").value).toBe("2");
    leave(f, "i500"); await settle(); await answers[2].lost();
    expect(sent()[2]).toBe("i500=2");
  });
  const lostThenRefused = async (code: string) => {
    const f = sheet();
    typeIn(f, "a", "12"); leave(f, "a"); await settle(); await answers[0].lost();
    typeIn(f, "b", "5"); press(f); await settle(); await answers[1].refused(code); await answers[2]?.ok();
    return f;
  };
  it.each(["INSUFFICIENT_PERMISSION", "UNKNOWN", "DUPLICATE"])("a lost call now refused (%s) does not hold the other lines, the refusal is shown, and the review waits", async (code) => {
    const f = await lostThenRefused(code);
    expect(sent()).toEqual(["a=12", "a=12", "b=5"]);
    expect(shown(f)).toMatchObject({ a: "12", b: "5" });
    expect(unsaid(f)).toBe('unsaved {"count":1}');
    expect(f.elements().some((e) => "refusal" in e.props && e.props.error)).toBe(true);
    dialog(f).onConfirm(); await settle(); await answers[3].refused(code);
    expect(act.submit).not.toHaveBeenCalled();
  });
  it.each([["DUPLICATE", false], ["DOCUMENT_NOT_DRAFT", false], ["UNKNOWN", true]])("refused with %s: the same id again: %s (an answer about the call itself ends it; any other says nothing of the first try)", async (code, same) => {
    const f = await lostThenRefused(code);
    leave(f, "a"); await settle();
    expect(sent().at(-1)).toBe("a=12");
    expect(id(3) === id(0)).toBe(same);
  });
});

// Whatever is typed, cleared, left, saved, lost (before or after the server took it) or refused: when the count goes to the review, the sheet shows what the server
// holds, that is what was confirmed, no call is taken twice, and no id carries two contents.
describe("random counting", () => {
  it.each(Array.from({ length: 200 }, (_, i) => i + 1))("round %i", async (seed) => {
    let x = seed * 7919;
    const dice = (n: number) => { x = (x * 48271) % 2147483647; return x % n; };
    const server: Record<string, string> = seed % 3 ? {} : { c: "4" };
    const f = sheet({ ...server });
    const seen = new Map<string, string>();
    act.record.mockImplementation(async (i: { requestId: string; lines: { itemId: string; countedQty: string }[] }) => {
      const what = JSON.stringify(i.lines);
      await new Promise((r) => setTimeout(r, 0));
      const luck = dice(10);
      if (luck === 0) throw new TypeError("offline");
      if (luck === 1) return { ok: false, code: "UNKNOWN" };
      if (luck === 2 && !seen.has(i.requestId)) return { ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ line: 1, field: "counted_qty", code: "invalid" }] } };
      if (seen.has(i.requestId)) expect(seen.get(i.requestId)).toBe(what);
      else { seen.set(i.requestId, what); for (const l of i.lines) server[l.itemId] = l.countedQty; }
      if (luck === 3) throw new TypeError("offline");
      return { ok: true, data: {}, warnings: [] };
    });
    let reviews = 0;
    let confirmed: unknown;
    // off or not, it is pressed: the guard is in what sends the count, not in the button. A dialog whose answer is on its way takes no press
    const confirm = () => { const d = dialog(f); if (d.pending) return; confirmed = shown(f); d.onConfirm(); };
    act.submit.mockImplementation(async () => {
      reviews++;
      const holds = { a: server.a ?? "", b: server.b ?? "", c: server.c ?? "" };
      expect(shown(f)).toEqual(holds);
      expect(confirmed).toEqual(holds); // what he read when he confirmed is what goes
      return { ok: false, code: "UNKNOWN" }; // the counting goes on
    });
    for (let step = 0; step < 40; step++) {
      const n = ["a", "b", "c"][dice(3)];
      const what = dice(9);
      if (what < 3) typeIn(f, n, String(dice(20)));
      else if (what === 3) typeIn(f, n, "");
      else if (what < 7) leave(f, n);
      else if (what === 7) { if (!button(f).disabled) press(f); }
      else confirm();
      if (dice(2)) await settle();
    }
    for (let i = 0; i < 30 && !reviews; i++) { confirm(); await settle(); await settle(); }
    for (let i = 0; i < 5; i++) await settle();
    expect(reviews).toBeGreaterThan(0);
    for (const r of act.submit.mock.results) await r.value;
  });
});
