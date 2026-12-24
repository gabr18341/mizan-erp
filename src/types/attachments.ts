/** The documents that take attachments (T009, migration 20270123000023). */
export type AttachmentDocType = "sales_invoice" | "sales_quote" | "purchase_invoice";
export const ATTACHMENT_DOC_TYPES = ["sales_invoice", "sales_quote", "purchase_invoice"] as const satisfies readonly AttachmentDocType[];

/** One live attachment of a document, as its page shows it. Its path in the bucket stays on the server: a file is opened by its id. */
export type DocumentAttachment = { id: string; /** the id the device gave the file when it was chosen: a lost answer is told from a lost file by it */ fileId: string; name: string; mime: string; size: number; at: string; /** who added it, when his e-mail is known */ by: string | null };
