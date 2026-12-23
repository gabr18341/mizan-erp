import { z } from "zod";

/** party_category_upsert: a new category needs its kind and Arabic name; an edit sends what changed (null clears the English name). */
export const partyCategorySchema = z.object({
  requestId: z.uuid().optional(),
  companyId: z.uuid(),
  id: z.uuid().optional(),
  kind: z.enum(["customer", "supplier"]).optional(),
  nameAr: z.string().trim().min(1).max(80).optional(),
  nameEn: z.string().trim().max(80).transform((s) => (s === "" ? null : s)).nullable().optional(),
  isActive: z.boolean().optional(),
}).refine((v) => (v.id ? true : !!v.kind && !!v.nameAr), { message: "required", path: ["nameAr"] });
export type PartyCategoryInput = z.infer<typeof partyCategorySchema>;
