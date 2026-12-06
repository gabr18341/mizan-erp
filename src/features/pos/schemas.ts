import { z } from "zod";

// The envelope only: the documents themselves are checked field by field by pos_sync, which answers per document
// (a bad document is rejected and kept as a sync issue, never lost). At most 50 documents per request (TRD 04 §5).
export const POS_BATCH_MAX = 50;

const docs = z.array(z.record(z.string(), z.unknown())).max(POS_BATCH_MAX);

export const posBatchSchema = z
  .strictObject({ shifts: docs.optional(), cash_movements: docs.optional(), invoices: docs.optional(), shift_closes: docs.optional() })
  .refine((b) => Object.values(b).reduce((n, v) => n + (v?.length ?? 0), 0) <= POS_BATCH_MAX, { message: "too_many" });

export const syncPosBatchSchema = z.object({ companyId: z.uuid(), terminalId: z.uuid(), batch: posBatchSchema });

export const posTerminalQuerySchema = z.object({ company: z.uuid(), terminal: z.uuid() });
export const posDeltaQuerySchema = posTerminalQuerySchema.extend({ since: z.iso.datetime({ offset: true }) });
