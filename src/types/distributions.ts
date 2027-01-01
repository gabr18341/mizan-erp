// T013 PR 4a: expenses recorded on the accounts of import expenses, and their distribution over a shipment. Every amount is in pounds and is what stands on the expense's account.
export type Basis = "value" | "quantity" | "weight";
export type SourceBasis = Basis | "manual";
export type DistributionShare = { invoiceLineId: string; amount: number };
export type DistributionSource = { lineNo: number; amount: number; shares: DistributionShare[] } & (
  | { /** of a branch this member cannot reach: nothing else of it is told */ hidden: true }
  | { hidden: false; journalLineId: string; entryId: string; number: string; date: string; sourceType: string; sourceId: string; code: string; nameAr: string; nameEn: string | null; description: string | null; basis: SourceBasis; debit: number; /** of the same entry, on the input tax */ tax: number; /** now, this distribution's own part not in it */ remaining: number });
export type DistributionRow = {
  id: string; number: string; status: "posted" | "cancelled"; date: string; amount: number; transit: number; inventory: number; cogs: number; loss: number; notes: string | null;
  invoiceId: string; invoiceNumber: string; createdAt: string; createdBy: string | null; cancelDate: string | null; cancelReason: string | null; cancelledBy: string | null;
  replaces: string | null; replacedBy: string | null; sources: DistributionSource[];
  /** the requests that made it and cancelled it: a press whose answer was lost finds itself here */ requests: string[];
};
/** From the side of an expense: what was distributed of it, and where. `hidden`: a shipment this member cannot reach. */
export type EntryDistributions = { amount: number; distributed: number; remaining: number; rows: { number: string; amount: number; invoiceId: string | null; invoiceNumber: string | null }[] };

/** An expense not distributed yet, or not all of it. */
export type OpenExpense = {
  journalLineId: string; entryId: string; number: string; date: string; sourceType: string; sourceId: string; code: string; nameAr: string; nameEn: string | null; basis: Basis; branch: string; description: string | null;
  currency: string; amountCurrency: number; amount: number; distributed: number; remaining: number; /** less than what is left when the account was credited by hand */ available: number; /** of the same entry, on the input tax */ tax: number;
};
export type UnallocatedReport = { rows: OpenExpense[]; count: number; found: number; remaining: number; other: number; net: number; dateFrom: string | null; dateTo: string; allBranches: boolean };

/** One line of a shipment as the window shares over it. `u`: base units awaited or kept. Figures as the server's text. */
export type ShareLine = {
  id: string; itemName: string; unitName: string; /** base units of one unit of the line */ factor: string; /** as invoiced */ qty: string; ordered: string; u: string; net: string;
  /** of the whole line as invoiced, in kg: typed before on this invoice, else the item's */ weight: string | null;
  /** the cost of what is kept, the distribution under edit taken out */ before: string;
};
