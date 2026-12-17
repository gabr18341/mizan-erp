import { createElement } from "react";
import type { ReactElement } from "react";
import { renderToStaticMarkup as html } from "react-dom/server";
import { describe, expect, it, vi } from "vitest";

vi.mock("@/lib/hooks/useUiMessages", () => ({
  useUiMessages: () => ({ select: { empty: "لا نتائج", clear: "امسح", loadFailed: "تعذّر", retry: "أعد", count: (n: number) => `${n}`, more: (n: number) => `${n}+` } }),
}));
import { SearchSelectField } from "../SearchSelectField";

const h = createElement as unknown as (type: unknown, props?: unknown, ...children: unknown[]) => ReactElement;
const OPTIONS = [{ value: "b1", label: "الفرع الرئيسي" }, { value: "b2", label: "فرع الخرطوم" }];

describe("SearchSelectField: a searchable select in a server-rendered GET form", () => {
  it("starts from the URL's value: the name is shown, the id is sent by the hidden input", () => {
    const out = html(h(SearchSelectField, { label: "الفرع", name: "branch", defaultValue: "b2", options: OPTIONS, placeholder: "كل الفروع", clearable: true }));
    expect(out).toContain('<input type="hidden" name="branch" value="b2"/>');
    expect(out).toMatch(/role="combobox"[^>]*placeholder="كل الفروع"[^>]*value="فرع الخرطوم"/);
    expect(out).toContain(">الفرع</label>");
  });
  it("no value: the placeholder (all) and an empty hidden input", () => {
    const out = html(h(SearchSelectField, { label: "الفرع", name: "branch", defaultValue: "", options: OPTIONS, placeholder: "كل الفروع" }));
    expect(out).toContain('<input type="hidden" name="branch" value=""/>');
    expect(out).toMatch(/role="combobox"[^>]*value=""/);
  });
  it("a value from the URL that is not an option is kept in the hidden input while the field shows the placeholder", () => {
    const out = html(h(SearchSelectField, { label: "الفرع", name: "branch", defaultValue: "gone", options: OPTIONS, placeholder: "كل الفروع" }));
    expect(out).toContain('<input type="hidden" name="branch" value="gone"/>');
    expect(out).toMatch(/role="combobox"[^>]*value=""/);
  });
});
