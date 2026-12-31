// The addresses of the receipts of purchases (T013), in a file of their own: the purchase form needs one of them and nothing else of the receipts. Pure.
export const receiptsHref = (companyId: string) => `/${companyId}/inventory/receipts`;
/** «استلم»: what arrived of a later purchase, one warehouse at a time. */
export const receiveHref = (companyId: string, invoiceId: string, warehouseId?: string) => `${receiptsHref(companyId)}/new?invoice=${invoiceId}${warehouseId ? `&warehouse=${warehouseId}` : ""}`;
export const receiptHref = (companyId: string, id: string) => `${receiptsHref(companyId)}/${id}`;
/** One sheet for each standing paper of the purchase. */
export const receiptsPrintHref = (companyId: string, invoiceId: string) => `${receiptsHref(companyId)}/print?invoice=${invoiceId}`;
