import { describe, expect, it } from "vitest";
import { auditFilters, auditHref, auditPage, changedFields, zonedMidnight } from "../model";

const TZ = "Africa/Khartoum"; // UTC+2

describe("the audit log page (nav N4b item 10)", () => {
  it("days in the company's zone; the 'to' day is inclusive; the cursor pages", () => {
    expect(zonedMidnight("2026-12-06", TZ)).toBe("2026-12-05T22:00:00.000Z");
    const r = auditFilters({ table: "sales_invoices", action: "post", user: "00000000-0000-4000-8000-000000000001", from: "2026-12-01", to: "2026-12-06",
      before_at: "2026-12-06T10:00:00Z", before_id: "77" }, TZ);
    expect(r.invalid).toEqual([]);
    expect(r.filters).toEqual({
      limit: 50, table_name: "sales_invoices", action: "post", user_id: "00000000-0000-4000-8000-000000000001",
      from: "2026-11-30T22:00:00.000Z", to: "2026-12-06T21:59:59.999999Z", cursor: { occurred_at: "2026-12-06T10:00:00Z", id: 77 },
    });
  });

  it("a malformed filter is named and never sent (the RPC would refuse the whole read)", () => {
    const r = auditFilters({ table: "x'; drop", user: "me", from: "6/12/2026", before_at: "x", before_id: "1" }, TZ);
    expect(r.invalid).toEqual(["table", "user", "from"]);
    expect(r.filters).toEqual({ limit: 50 });
  });

  it("says which fields an update changed, and reads the RPC's page", () => {
    expect(changedFields({ name: "a", phone: "1", updated_at: "t1" }, { name: "b", phone: "1", updated_at: "t2" })).toEqual(["name"]);
    expect(changedFields(null, { id: "x", name: "a", qty: 1 })).toEqual(["name", "qty"]);
    const p = auditPage({ items: [{ id: 5, occurred_at: "2026-12-06T10:00:00Z", action: "update", table_name: "customers", old_data: { phone: "1" }, new_data: { phone: "2" } }],
      next_cursor: { occurred_at: "2026-12-06T10:00:00Z", id: 5 } });
    expect(p.rows[0]).toMatchObject({ id: 5, action: "update", table: "customers", changed: ["phone"], userId: null });
    expect(p.next).toEqual({ occurredAt: "2026-12-06T10:00:00Z", id: 5 });
    expect(auditPage({ items: [], next_cursor: null })).toEqual({ rows: [], next: null });
  });

  it("keeps the filters on the next page's address", () => {
    expect(auditHref("/c/settings/audit", { table: "customers", action: "", user: "", from: "", to: "" }, { occurredAt: "2026-12-06T10:00:00Z", id: 5 }))
      .toBe("/c/settings/audit?table=customers&before_at=2026-12-06T10%3A00%3A00Z&before_id=5");
    expect(auditHref("/c/settings/audit", { table: "", action: "", user: "", from: "", to: "" }, null)).toBe("/c/settings/audit");
  });
});
