"use server";

import type { z } from "zod";
import { fail, validationFailed } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import type { Json } from "@/types/database";
import { inventoryService } from "./service";
import {
  barcodeSchema, branchPriceSchema, bulkPriceSchema, categorySchema, importApplySchema, importValidateSchema, itemSchema, priceListSchema, unitSchema,
} from "./schemas";

// Order per TRD 08 §2: zod first, then session, then exactly one service call. Not exported (a "use server" module may only
// export async functions).
async function run<S extends z.ZodType>(
  schema: S,
  input: unknown,
  call: (data: z.output<S>) => Promise<ActionResult<Json>>,
): Promise<ActionResult<Json>> {
  const parsed = schema.safeParse(input);
  if (!parsed.success) return validationFailed(parsed.error);
  if (!(await inventoryService.currentUserId())) return fail("NOT_AUTHENTICATED");
  return call(parsed.data);
}

export async function saveItemAction(input: z.input<typeof itemSchema>) {
  return run(itemSchema, input, inventoryService.saveItem);
}
export async function generateBarcodeAction(input: z.input<typeof barcodeSchema>) {
  return run(barcodeSchema, input, inventoryService.generateBarcode);
}
export async function saveCategoryAction(input: z.input<typeof categorySchema>) {
  return run(categorySchema, input, inventoryService.saveCategory);
}
export async function saveUnitAction(input: z.input<typeof unitSchema>) {
  return run(unitSchema, input, inventoryService.saveUnit);
}
export async function savePriceListAction(input: z.input<typeof priceListSchema>) {
  return run(priceListSchema, input, inventoryService.savePriceList);
}
export async function setBranchPriceAction(input: z.input<typeof branchPriceSchema>) {
  return run(branchPriceSchema, input, inventoryService.setBranchPrice);
}
export async function bulkPriceAction(input: z.input<typeof bulkPriceSchema>) {
  return run(bulkPriceSchema, input, inventoryService.bulkPrice);
}
export async function validateImportAction(input: z.input<typeof importValidateSchema>) {
  return run(importValidateSchema, input, inventoryService.validateImport);
}
export async function importItemsAction(input: z.input<typeof importApplySchema>) {
  return run(importApplySchema, input, inventoryService.applyImport);
}
