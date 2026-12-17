import { createElement } from "react";
import { renderToStaticMarkup as html } from "react-dom/server";
import { describe, expect, it, vi } from "vitest";
import { NotFound } from "../NotFound";

vi.mock("next/navigation", () => ({ usePathname: () => "/c1/missing", useParams: () => ({ companyId: "c1" }) }));

const messages = { eyebrow: "خطأ", title: "الصفحة غير موجودة", body: "لم نجد هذه الصفحة.", pathLabel: "العنوان", home: "الرئيسية", back: "رجوع" };

describe("NotFound landmark (review B1)", () => {
  it("standing alone it is the page's <main>", () => {
    const out = html(createElement(NotFound, { messages }));
    expect(out).toMatch(/^<main class="mz-notfound"/);
  });
  it("inset (inside AppShell's <main id=\"main\">) it renders no second <main>", () => {
    const out = html(createElement(NotFound, { messages, inset: true }));
    expect(out).not.toContain("<main");
    expect(out).toMatch(/^<div class="mz-notfound mz-notfound--inset"/);
  });
});
