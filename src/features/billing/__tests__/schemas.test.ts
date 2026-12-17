import { describe, expect, it } from "vitest";
import { settingsSchema } from "../schemas";

describe("settingsSchema (fix round 1 m2: a platform WhatsApp number wa.me can open)", () => {
  it("accepts a Sudanese or international number, or none", () => {
    for (const v of ["0912345678", "+249 91 234 5678", "+966565950609", null, ""]) expect(settingsSchema.safeParse({ whatsappNumber: v }).success).toBe(true);
  });
  it("refuses a local number of no country and garbage", () => {
    for (const v of ["12345", "05551234", "abc"]) expect(settingsSchema.safeParse({ whatsappNumber: v }).success).toBe(false);
  });
});
