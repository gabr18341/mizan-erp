// Who may continue (replace) a sale draft: its creator, or a member who may cancel drafts (sales.invoice.cancel, the branch manager).
// The server says the same (sales_invoice_save_draft refuses everyone else with DRAFT_NOT_OWN); this only keeps the UI from offering it.
export function canContinueDraft(d: { createdBy: string | null }, me: string | null, canCancelDraft: boolean): boolean {
  if (!me) return false;
  return d.createdBy === me || canCancelDraft;
}
