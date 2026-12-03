import { createElement } from "react";
import type { ReactElement } from "react";
import { renderToStaticMarkup as html } from "react-dom/server";
import { describe, expect, it } from "vitest";
import { DataTable } from "../DataTable";

const h = createElement as unknown as (type: unknown, props?: unknown, ...children: unknown[]) => ReactElement;

describe("DataTable totals footer (m3-1)", () => {
  it("the footer carries its own class, so its styles never depend on the base .mz-table tfoot rule", () => {
    const out = html(h(DataTable, {
      rows: [{ id: "a", q: "1" }], rowKey: (r: { id: string }) => r.id,
      columns: [{ key: "n", header: "الصنف", kind: "name", cell: () => "سكر" }, { key: "q", header: "الكمية", kind: "num", cell: (r: { q: string }) => r.q }],
      footer: { n: "الإجمالي", q: "1" },
    }));
    expect(out).toMatch(/<tfoot class="mz-table__foot"><tr class="mz-table__total">/);
  });
});
