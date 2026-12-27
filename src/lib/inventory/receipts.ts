// The receipt papers of purchases (T013): their addresses. Pure, server and client safe.
export const receiptHref = (companyId: string, id: string) => `/${companyId}/inventory/receipts/${id}`;
/** One sheet for each standing paper of the purchase. */
export const receiptsPrintHref = (companyId: string, invoiceId: string) => `/${companyId}/inventory/receipts/print?invoice=${invoiceId}`;
