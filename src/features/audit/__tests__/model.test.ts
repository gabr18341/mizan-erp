import { describe, expect, it } from "vitest";
import { auditFilters, auditHref, auditPage, zonedMidnight } from "../model";

const TZ = "Africa/Khartoum"; // UTC+2

describe("the audit log page (nav N4b item 10)", () => {
  it("days in the company's zone; the 'to' day is inclusive; the cursor pages", () => {
    expect(zonedMidnight("2026-12-06", TZ)).toBe("2026-12-05T22:00:00.000Z");
    const r = auditFilters({ table: "sales_invoices", number: "INV-٠٠٤٢", user: "00000000-0000-4000-8000-000000000001", from: "2026-12-01", to: "2026-12-06",
      before_at: "2026-12-06T10:00:00Z", before_id: "77" }, TZ);
    expect(r.invalid).toEqual([]);
    expect(r.filters).toEqual({
      view: "operations", limit: 50, table_name: "sales_invoices", number: "INV-0042", user_id: "00000000-0000-4000-8000-000000000001",
      from: "2026-11-30T22:00:00.000Z", to: "2026-12-06T21:59:59.999999Z", cursor: { occurred_at: "2026-12-06T10:00:00Z", id: 77 },
    });
  });

  it("a malformed filter is named and never sent (the RPC would refuse the whole read)", () => {
    const r = auditFilters({ table: "x'; drop", user: "me", from: "31/02/2026", before_at: "x", before_id: "1" }, TZ);
    expect(r.invalid).toEqual(["table", "user", "from"]);
    expect(r.filters).toEqual({ view: "operations", limit: 50 });
  });

  it("reads the RPC's page", () => {
    const p = auditPage({ items: [{ id: 5, occurred_at: "2026-12-06T10:00:00Z", action: "update", table_name: "customers", old_data: { phone: "1" }, new_data: { phone: "2" } }],
      next_cursor: { occurred_at: "2026-12-06T10:00:00Z", id: 5 } });
    expect(p.operations[0]).toMatchObject({ id: 5, action: "update", table: "customers", before: { phone: "1" }, after: { phone: "2" }, userId: null });
    expect(p.next).toEqual({ occurredAt: "2026-12-06T10:00:00Z", id: 5 });
    expect(auditPage({ items: [], next_cursor: null })).toEqual({ operations: [], next: null });
  });

  it("keeps the filters on the next page's address", () => {
    expect(auditHref("/c/settings/audit", { table: "customers", number: "", user: "", from: "", to: "" }, { occurredAt: "2026-12-06T10:00:00Z", id: 5 }))
      .toBe("/c/settings/audit?table=customers&before_at=2026-12-06T10%3A00%3A00Z&before_id=5");
    expect(auditHref("/c/settings/audit", { table: "", number: "", user: "", from: "", to: "" }, null)).toBe("/c/settings/audit");
  });

  it("reads a date as the field sends it: day/month/year, Latin or Arabic digits, or ISO; the company's days, the 'to' day inclusive", () => {
    const days = { from: "2026-12-24T22:00:00.000Z", to: "2026-12-26T21:59:59.999999Z" };
    for (const [from, to] of [["25/12/2026", "26/12/2026"], ["٢٥/١٢/٢٠٢٦", "۲۶/۱۲/۲۰۲۶"], ["2026-12-25", "2026-12-26"], ["25-12-2026", "26.12.2026"]]) {
      const r = auditFilters({ from, to }, TZ);
      expect(r.invalid).toEqual([]);
      expect(r.inverted).toBe(false);
      expect(r.filters).toMatchObject(days);
      // the form holds the ISO day, which DateFilter shows as day/month/year
      expect(r.form).toMatchObject({ from: "2026-12-25", to: "2026-12-26" });
    }
    expect(auditFilters({ from: "6/12/2026" }, TZ).filters.from).toBe("2026-12-05T22:00:00.000Z");
  });

  it("what is not a date is named, never sent, and kept as typed for its field", () => {
    for (const bad of ["31/02/2026", "2026-02-31", "أمس", "12/2026", "25/12/26"]) {
      const r = auditFilters({ from: bad, to: bad }, TZ);
      expect(r.invalid).toEqual(["from", "to"]);
      expect(r.filters).toEqual({ view: "operations", limit: 50 });
      expect(r.form).toMatchObject({ from: bad, to: bad });
      expect(r.inverted).toBe(false);
    }
  });

  it("a start after the end is said (as the reports do), so the page reads nothing", () => {
    expect(auditFilters({ from: "27/12/2026", to: "26/12/2026" }, TZ).inverted).toBe(true);
    expect(auditFilters({ from: "26/12/2026", to: "26/12/2026" }, TZ).inverted).toBe(false);
  });

  it("the next page applies the same days as the typed dates", () => {
    const first = auditFilters({ from: "٢٥/١٢/٢٠٢٦", to: "26/12/2026" }, TZ);
    const next = new URL(auditHref("/c/settings/audit", first.form, { occurredAt: "2026-12-26T10:00:00Z", id: 5 }), "http://x");
    const second = auditFilters(Object.fromEntries(next.searchParams), TZ);
    expect(second.invalid).toEqual([]);
    expect(second.filters).toEqual({ ...first.filters, cursor: { occurred_at: "2026-12-26T10:00:00Z", id: 5 } });
  });
});

