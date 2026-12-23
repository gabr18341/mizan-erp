import { describe, expect, it, vi } from "vitest";

vi.mock("@/lib/supabase/server", () => ({ createServerClient: vi.fn() }));
import ar from "@/i18n/ar.json";
import { employeePayload } from "../service";
import { employeeSchema } from "../schemas";
import { hrRows, hrTemplate } from "../hr-import-model";

// T009: an employee's e-mail, address and emergency contact.
const C = "11111111-1111-4111-8111-111111111111";
const payload = (contact?: object) => employeePayload(employeeSchema.parse({ companyId: C, fullName: "سارة", ...(contact ? { contact } : {}) })) as Record<string, unknown>;

describe("an employee's contact data", () => {
  it("each value under its own key, an emptied one null", () => {
    expect(payload({ email: " s@example.com ", address: "بحري", emergencyName: "علي", emergencyRelation: "الأب", emergencyPhone: "0912" }))
      .toEqual({ full_name: "سارة", email: "s@example.com", address: "بحري", emergency_contact: { name: "علي", relation: "الأب", phone: "0912" } });
    expect(payload({ email: null, address: "", emergencyName: null, emergencyRelation: null, emergencyPhone: null }))
      .toEqual({ full_name: "سارة", email: null, address: null, emergency_contact: { name: null, relation: null, phone: null } });
  });
  it("a form without them sends none of the keys (nothing is emptied behind a member who does not see them)", () => {
    expect(payload()).toEqual({ full_name: "سارة" });
  });
  it("the file's columns, and a template that reads back clean with its samples in the right column", () => {
    const table = hrTemplate("employees", "ar").replace("\uFEFF", "").trim().split("\r\n").map((l) => l.split(","));
    const r = hrRows("employees", table);
    expect(r.problems).toEqual([]);
    expect(r.rows[0]).toMatchObject({ email: "ahmed@example.com", address: "أم درمان، الثورة", emergency_name: "علي حسن", emergency_relation: "الأب", emergency_phone: "0912000001" });
  });
  it("every field a refusal names has its sentence", () => {
    const at = (path: string) => path.split(".").reduce<unknown>((o, k) => (o as Record<string, unknown> | undefined)?.[k], ar.hr.errors);
    for (const f of ["email", "address", "emergency_name", "emergency_relation", "emergency_phone", "emergency_contact", "emergency_contact.name", "emergency_contact.relation", "emergency_contact.phone"]) expect(at(`${f}.invalid`), f).toEqual(expect.any(String));
  });
});
