import { describe, expect, it, vi } from "vitest";
import { driveForm } from "@/lib/__tests__/form-driver";
import { DateInput } from "../DateInput";
import { onSay, stopAtUnreadDate, stopSubmit, UNREAD_DATE } from "../unread-date";

// T009 review: a date that cannot be read reached the form as an empty one, and the document was saved without it. In a browser: e2e/document-date.spec.ts.
const M = { placeholder: "", format: "format", notReal: "notReal", before: () => "before", after: () => "after", required: "required", pick: "" };
const field = (over: object = {}) => {
  const f = driveForm(<DateInput label="d" value="" onChange={() => {}} messages={M} {...over} />);
  return () => f.elements().find((e) => e.props.type === "text")!.props as Record<string, unknown>;
};

describe("the field that holds text which is not a date", () => {
  it.each([["31/11/2026", true], ["14/11", true], ["", false], ["25/12/2026", false]])("«%s»: marked %s", (text, marked) => {
    const f = driveForm(<DateInput label="d" value={text === "25/12/2026" ? "2026-12-25" : ""} initialText={text === "25/12/2026" ? undefined : text} onChange={() => {}} messages={M} />);
    expect(UNREAD_DATE in (f.elements().find((e) => e.props.type === "text")!.props as object)).toBe(marked);
  });
  it("a day out of its limits is not taken either; a required field left empty is the form's own matter", () => {
    expect(field({ initialText: "25/12/2026", max: "2026-12-24" })()).toHaveProperty(UNREAD_DATE);
    expect(field({ required: true })()).not.toHaveProperty(UNREAD_DATE);
  });
  it("a page that keeps its last good day while the text cannot be read (attendance): marked too", () => {
    const f = driveForm(<DateInput label="d" value="2026-12-20" onChange={() => {}} messages={M} />);
    const text = () => f.elements().find((e) => e.props.type === "text")!.props as Record<string, unknown>;
    expect(text()).not.toHaveProperty(UNREAD_DATE);
    (text().onChange as (e: object) => void)({ target: { value: "31/11/2026", selectionStart: null }, nativeEvent: {} });
    expect(text()).toHaveProperty(UNREAD_DATE);
    (text().onChange as (e: object) => void)({ target: { value: "20/12/2026", selectionStart: null }, nativeEvent: {} });
    expect(text()).not.toHaveProperty(UNREAD_DATE);
  });
  it("not a filter whose text the server reads, nor a field that is off, nor one whose own value the form holds", () => {
    expect(field({ initialText: "31/11/2026", textName: "from" })()).not.toHaveProperty(UNREAD_DATE);
    expect(field({ initialText: "31/11/2026", disabled: true })()).not.toHaveProperty(UNREAD_DATE);
    expect(field({ value: "2026-12-25", max: "2026-12-24" })()).not.toHaveProperty(UNREAD_DATE);
  });
});

describe("what is stopped", () => {
  it("the submit: it goes no further, and the first such field has the focus", () => {
    const e = new Event("submit", { cancelable: true }), stop = vi.spyOn(e, "stopPropagation"), first = { focus: vi.fn() }, second = { focus: vi.fn() };
    stopSubmit(e, first);
    stopSubmit(e, second);
    expect(e.defaultPrevented).toBe(true);
    expect(stop).toHaveBeenCalled();
    expect([first.focus.mock.calls.length, second.focus.mock.calls.length]).toEqual([1, 0]);
  });
  it("a button that saves without one: every such field on the screen says so; one on a page kept hidden does not count", () => {
    const make = (rects: number) => Object.assign(new EventTarget(), { getClientRects: () => ({ length: rects }), focus: vi.fn(), said: vi.fn() });
    const hidden = make(0), a = make(1), b = make(1), within = (...f: object[]) => ({ querySelectorAll: () => f }) as unknown as ParentNode;
    for (const f of [hidden, a, b]) onSay(f as unknown as HTMLElement, f.said);
    expect(stopAtUnreadDate(within(hidden, a, b))).toBe(true);
    expect([hidden, a, b].map((f) => [f.said.mock.calls.length, f.focus.mock.calls.length])).toEqual([[0, 0], [1, 1], [1, 0]]);
    expect(stopAtUnreadDate(within(hidden))).toBe(false);
    // behind an open dialog the page's fields cannot be reached: only the dialog's own count
    vi.stubGlobal("document", { querySelector: () => within(), querySelectorAll: () => [a] });
    expect(stopAtUnreadDate()).toBe(false);
    vi.stubGlobal("document", { querySelector: () => null, querySelectorAll: () => [a] });
    expect(stopAtUnreadDate()).toBe(true);
    vi.unstubAllGlobals();
  });
});
