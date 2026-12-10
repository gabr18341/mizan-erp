import { z } from "zod";

/** the online close of a shift (pos_shift_close): the cash counted in the drawer, at most 2 decimals */
export const closeShiftSchema = z.object({
  companyId: z.uuid(),
  shiftId: z.uuid(),
  counted: z.string().regex(/^[0-9]{1,12}(\.[0-9]{1,2})?$/),
});
