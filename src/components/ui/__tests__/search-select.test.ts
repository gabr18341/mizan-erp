import { createElement } from "react";
import type { ReactElement } from "react";
import { renderToStaticMarkup as html } from "react-dom/server";
import { describe, expect, it } from "vitest";
import { SearchSelect } from "../SearchSelect";
import { SearchSelectList } from "../search-select-engine";
import { filterOptions, foldSearch, groupOptions, nextEnabled, selectKey, typedActive, typedChoice, visibleOptions } from "../search-select-model";
import type { SelectOption } from "../search-select-model";

const h = createElement as unknown as (type: unknown, props?: unknown, ...children: unknown[]) => ReactElement;

const accounts: SelectOption[] = [
  { value: "1", label: "الصندوق الرئيسي", hint: "1101", group: "الأصول" },
  { value: "2", label: "بنك الخرطوم", hint: "1102", group: "الأصول", keywords: "Bank of Khartoum" },
  { value: "3", label: "الذمم المدينة", hint: "1200", group: "الأصول", disabled: true },
  { value: "4", label: "مصروف الإيجار", hint: "5101", group: "المصروفات" },
  { value: "5", label: "مصروف الكهرباء والمياه", hint: "5102", group: "المصروفات" },
];
const messages = { empty: "لا يوجد خيار مطابق", clear: "مسح الاختيار", loadFailed: "تعذّر تحميل القائمة", retry: "أعد المحاولة", count: (n: number) => `${n} خيارات`, more: (n: number) => `${n} أخرى` };

describe("foldSearch", () => {
  it("folds the spellings people type", () => {
    expect(foldSearch("أحمد")).toBe(foldSearch("احمد"));
    expect(foldSearch("إيجار")).toBe(foldSearch("ايجار"));
    expect(foldSearch("مدرسة")).toBe(foldSearch("مدرسه"));
    expect(foldSearch("مستشفى")).toBe(foldSearch("مستشفي"));
    expect(foldSearch("مُحَمَّد")).toBe("محمد");
    expect(foldSearch("كـــيلو")).toBe("كيلو");
    expect(foldSearch("١١٠١")).toBe("1101");
    expect(foldSearch("۵")).toBe("5");
    expect(foldSearch("  BANK  of ")).toBe("bank of");
  });
});

describe("filterOptions", () => {
  it("an empty query keeps every option in order", () => {
    expect(filterOptions(accounts, " ").map((o) => o.value)).toEqual(["1", "2", "3", "4", "5"]);
  });
  it("every word must match, in any order, across label, code and keywords", () => {
    expect(filterOptions(accounts, "مصروف مياه").map((o) => o.value)).toEqual(["5"]);
    expect(filterOptions(accounts, "المياه مصروف").map((o) => o.value)).toEqual(["5"]);
    expect(filterOptions(accounts, "khartoum").map((o) => o.value)).toEqual(["2"]);
    expect(filterOptions(accounts, "٥١٠٢").map((o) => o.value)).toEqual(["5"]);
  });
  it("Arabic spelling differences still match (ايجار finds الإيجار)", () => {
    expect(filterOptions(accounts, "ايجار").map((o) => o.value)).toEqual(["4"]);
  });
  it("labels and codes that start with the query come first", () => {
    const list: SelectOption[] = [{ value: "a", label: "زيت السمسم" }, { value: "b", label: "سمسم مقشور" }];
    expect(filterOptions(list, "سمسم").map((o) => o.value)).toEqual(["b", "a"]);
    expect(filterOptions(accounts, "11").map((o) => o.value)).toEqual(["1", "2"]);
  });
  it("no match gives an empty list", () => {
    expect(filterOptions(accounts, "زبادي")).toEqual([]);
  });
});

describe("groupOptions and nextEnabled", () => {
  it("groups keep first-appearance order", () => {
    const g = groupOptions([accounts[3]!, accounts[0]!, accounts[4]!]);
    expect(g.map((x) => x.group)).toEqual(["المصروفات", "الأصول"]);
    expect(g[0]!.items.map((o) => o.value)).toEqual(["4", "5"]);
  });
  it("skips disabled options and wraps", () => {
    expect(nextEnabled(accounts, 1, 1)).toBe(3);
    expect(nextEnabled(accounts, 3, -1)).toBe(1);
    expect(nextEnabled(accounts, 4, 1)).toBe(0);
    expect(nextEnabled([{ value: "x", label: "x", disabled: true }], -1, 1)).toBe(-1);
  });
});

describe("selectKey (keyboard)", () => {
  const s = (open: boolean, active: number, options = accounts) => ({ open, active, options });
  it("ArrowDown opens on the first option, then moves past disabled ones", () => {
    expect(selectKey("ArrowDown", false, s(false, -1))).toEqual({ action: { type: "open", active: 0 }, prevent: true });
    expect(selectKey("ArrowDown", false, s(true, 1)).action).toEqual({ type: "move", active: 3 });
  });
  it("ArrowUp opens on the last option; Alt+ArrowUp closes", () => {
    expect(selectKey("ArrowUp", false, s(false, -1)).action).toEqual({ type: "open", active: 4 });
    expect(selectKey("ArrowUp", true, s(true, 2)).action).toEqual({ type: "close" });
  });
  it("Home/End and PageDown/PageUp move within an open list", () => {
    expect(selectKey("End", false, s(true, 0)).action).toEqual({ type: "move", active: 4 });
    expect(selectKey("Home", false, s(true, 4)).action).toEqual({ type: "move", active: 0 });
    expect(selectKey("PageDown", false, s(true, 0)).action).toEqual({ type: "move", active: 4 });
    expect(selectKey("Home", false, s(false, -1))).toEqual({ action: { type: "none" }, prevent: false });
  });
  it("Enter picks the highlight, or the only option left, and never submits while open", () => {
    expect(selectKey("Enter", false, s(true, 3))).toEqual({ action: { type: "pick", index: 3 }, prevent: true });
    expect(selectKey("Enter", false, s(true, -1, [accounts[4]!]))).toEqual({ action: { type: "pick", index: 0 }, prevent: true });
    expect(selectKey("Enter", false, s(true, -1))).toEqual({ action: { type: "none" }, prevent: true });
    expect(selectKey("Enter", false, s(true, 2)).action).toEqual({ type: "none" }); // disabled
  });
  it("Enter on a closed field opens the list (highlighting the chosen option) and never submits the form", () => {
    expect(selectKey("Enter", false, s(false, -1))).toEqual({ action: { type: "open", active: -1 }, prevent: true });
  });
  it("Tab takes the highlighted option, or the only one left, and lets the focus move on", () => {
    expect(selectKey("Tab", false, s(true, 3))).toEqual({ action: { type: "pick", index: 3 }, prevent: false });
    expect(selectKey("Tab", false, s(true, -1, [accounts[4]!]))).toEqual({ action: { type: "pick", index: 0 }, prevent: false });
    // several matches and none highlighted, or nothing matches: the list closes and the old choice stays
    expect(selectKey("Tab", false, s(true, -1))).toEqual({ action: { type: "close" }, prevent: false });
    expect(selectKey("Tab", false, s(true, -1, []))).toEqual({ action: { type: "close" }, prevent: false });
    expect(selectKey("Tab", false, s(true, 2))).toEqual({ action: { type: "close" }, prevent: false }); // disabled highlighted, several left
    expect(selectKey("Tab", false, s(false, -1))).toEqual({ action: { type: "none" }, prevent: false });
  });
  it("Escape closes an open list only; a closed one lets a dialog have it", () => {
    expect(selectKey("Escape", false, s(true, 0))).toEqual({ action: { type: "close" }, prevent: true });
    expect(selectKey("Escape", false, s(false, -1)).prevent).toBe(false);
  });
});

describe("typing: the first match is highlighted, so Enter or Tab takes it (C1)", () => {
  const typeThenTab = (query: string) => {
    const { shown } = visibleOptions(accounts, query, 80);
    const active = typedActive(shown, query);
    const { action } = selectKey("Tab", false, { open: true, active, options: shown });
    return action.type === "pick" ? shown[action.index]!.value : null;
  };
  it("type 5101 then Tab chooses 5101; a name typed without hamza and Tab chooses it", () => {
    expect(typeThenTab("5101")).toBe("4");
    expect(typeThenTab("ايجار")).toBe("4");
  });
  it("several matches: the first that can be chosen (a disabled one is skipped)", () => {
    expect(typeThenTab("مصروف")).toBe("4");
    expect(typeThenTab("12")).toBe(null); // 1200 is disabled: «12» matches nothing else that can be chosen
  });
  it("type with no match then Tab keeps the old value (nothing picked)", () => {
    expect(typeThenTab("zzz")).toBe(null);
  });
  it("an empty box highlights nothing", () => {
    expect(typedActive(visibleOptions(accounts, "", 80).shown, " ")).toBe(-1);
  });
  it("visibleOptions draws `limit` options in grouped order and counts every match", () => {
    const v = visibleOptions(accounts, "", 3);
    expect(v.total).toBe(5);
    expect(v.shown.map((o) => o.value)).toEqual(["1", "2", "3"]);
    expect(visibleOptions(accounts, "مصروف", 80).groups.map((g) => g.group)).toEqual(["المصروفات"]);
  });
  it("filtering is the same when the folded texts come from the cache (second pass)", () => {
    expect(filterOptions(accounts, "khartoum").map((o) => o.value)).toEqual(["2"]);
    expect(filterOptions(accounts, "khartoum").map((o) => o.value)).toEqual(["2"]);
  });
});

describe("typedChoice: text left in the field before the list's code arrived (pending pick)", () => {
  it("chooses what Tab would have: the first match that can be chosen", () => {
    expect(typedChoice(accounts, "5101", 80)?.value).toBe("4");
    expect(typedChoice(accounts, "ايجار", 80)?.value).toBe("4");
    expect(typedChoice(accounts, "مصروف", 80)?.value).toBe("4"); // several: the first
    expect(typedChoice(accounts, "khartoum", 80)?.value).toBe("2"); // a hidden keyword
  });
  it("skips a disabled match; only disabled ones, no match or an empty text choose nothing (the old choice stays)", () => {
    expect(typedChoice(accounts, "1200", 80)).toBeNull();
    expect(typedChoice(accounts, "zzz", 80)).toBeNull();
    expect(typedChoice(accounts, "", 80)).toBeNull();
    expect(typedChoice(accounts, "  ", 80)).toBeNull();
  });
  it("agrees with typing then Tab once the list is there", () => {
    for (const q of ["5101", "مصروف", "بنك", "zzz", "1200"]) {
      const { shown } = visibleOptions(accounts, q, 80);
      const { action } = selectKey("Tab", false, { open: true, active: typedActive(shown, q), options: shown });
      expect(typedChoice(accounts, q, 80)?.value ?? null).toBe(action.type === "pick" ? shown[action.index]!.value : null);
    }
  });
});

describe("SearchSelect markup", () => {
  const base = { label: "الحساب", options: accounts, messages };
  const list = (options: SelectOption[], limit = 80) => {
    const v = visibleOptions(options, "", limit);
    return html(h(SearchSelectList, { id: "f", label: "الحساب", groups: v.groups, total: v.total, active: -1, selected: "", messages, onChoose: () => {}, onActive: () => {} }));
  };
  it("is an ARIA combobox; its listbox (drawn while open) has the id the field controls, with groups", () => {
    const closed = html(h(SearchSelect, base));
    expect(closed).toContain('role="combobox"');
    expect(closed).toContain('aria-haspopup="listbox"');
    expect(closed).not.toContain("aria-controls"); // only while expanded
    const out = list(accounts);
    expect(out).toContain('id="f-list"');
    expect(out).toContain('role="listbox"');
    expect(out.match(/role="option"/g)).toHaveLength(5);
    expect(out.match(/role="group"/g)).toHaveLength(2);
    expect(out).toContain('aria-disabled="true"');
  });
  it("group ids come from the group's index, not its text: valid ids even for labels with spaces, each group named by its own", () => {
    const options = [
      { value: "a", label: "أ", group: "المصروفات العمومية والإدارية" },
      { value: "b", label: "ب", group: "x\"y <z>" },
    ];
    const out = list(options);
    const ids = [...out.matchAll(/class="mz-select__group"[^>]*|id="([^"]+)" class="mz-select__group"/g)].map((m) => m[1]).filter(Boolean);
    const labelled = [...out.matchAll(/role="group" aria-labelledby="([^"]+)"/g)].map((m) => m[1]);
    expect(labelled).toHaveLength(2);
    expect(ids).toEqual(labelled);
    for (const gid of labelled) expect(gid).toMatch(/^[^\s"<>]+-g[0-9]+$/);
    expect(new Set(labelled).size).toBe(2);
  });
  it("shows the chosen label and code; the list is hidden while closed", () => {
    const out = html(h(SearchSelect, { ...base, value: "4" }));
    expect(out).toContain('value="مصروف الإيجار"');
    expect(out).toContain("5101");
    expect(out).toContain('aria-expanded="false"');
    // closed: no list is drawn at all (a page of pickers carries no options in its markup)
    expect(out).not.toContain("mz-select__pop");
    expect(out).not.toContain('role="option"');
    // the code is read with the field
    const code = out.match(/id="([^"]+-code)"/)?.[1];
    expect(out).toMatch(new RegExp(`aria-describedby="${code}"`));
  });
  it("no failure message before anything failed (the message and its retry come from `messages`)", () => {
    expect(html(h(SearchSelect, base))).not.toContain("mz-select__failed");
  });
  it("compact (a table cell) marks the field for the narrower arrow; a plain field does not", () => {
    expect(html(h(SearchSelect, { ...base, compact: true }))).toContain("mz-select--compact");
    expect(html(h(SearchSelect, base))).not.toContain("mz-select--compact");
  });
  it("Enter, Tab and the list are the engine's: the field alone holds no option text", () => {
    const out = html(h(SearchSelect, { ...base, open: true }));
    expect(out).not.toContain("مصروف الكهرباء");
  });
  it("a named field sends its value with the form (defaultValue)", () => {
    const out = html(h(SearchSelect, { ...base, name: "account", defaultValue: "2" }));
    expect(out).toContain('<input type="hidden" name="account" value="2"/>');
  });
  it("placeholder, required, error and a hidden label", () => {
    const out = html(h(SearchSelect, { ...base, placeholder: "اختر الحساب", required: true, error: "اختر حساباً", labelHidden: true }));
    expect(out).toContain('placeholder="اختر الحساب"');
    expect(out).toContain('aria-required="true"');
    expect(out).toContain('aria-invalid="true"');
    expect(out).toContain('role="alert"');
    expect(out).toMatch(/<label[^>]*class="mz-sr"/);
  });
  it("an optional chosen field can be cleared; a required one cannot", () => {
    expect(html(h(SearchSelect, { ...base, value: "1", clearable: true }))).toContain('aria-label="مسح الاختيار — الحساب"');
    expect(html(h(SearchSelect, { ...base, value: "1", clearable: true, required: true }))).not.toContain("مسح الاختيار");
  });
  it("a long list draws `limit` options and says how many more match", () => {
    const many = Array.from({ length: 120 }, (_, i) => ({ value: String(i), label: `عميل ${i}` }));
    const out = list(many, 50);
    expect(out.match(/role="option"/g)).toHaveLength(50);
    expect(out).toContain("70 أخرى");
  });
});
