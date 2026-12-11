-- T004 follow-ups Task 5 (N1/N2): transfer-receipt images (bucket payment-attachments) are readable by branch, not by company.
--
-- Decisions
--   * Before (20270112000007): any member holding a sales permission could read EVERY object under the company's folder by path, so a branch-limited
--     cashier could open another branch's receipt images. Now an object is readable when a row the caller can read under its own RLS names it:
--       - public.document_payments.attachment_path   (document_payments_select: branch scope + a sales permission),
--       - public.vouchers.attachment_path            (vouchers_select: branch, or the destination box's branch, + a cash permission),
--       - a DRAFT invoice's draft_payments[*].attachment_path (sales_invoices_select).
--     The subqueries run as the caller, so those policies apply inside this one. No new function, no RPC, no service role.
--   * An object no row names (an upload not yet saved, a draft that was replaced, an orphan) is readable by nobody through the API: the viewer opens
--     the images of saved documents only. The upload itself (insert policy) is unchanged and does not need a select (upsert is false).
--   * A first folder that is not a uuid is denied (the case keeps the cast from being evaluated for it).
--   * The two indexes serve the policy's lookups (company_id + attachment_path); partial, because most rows carry no image.
--   * The insert policy payment_attachments_insert is NOT touched.
--
-- Redefines: policy payment_attachments_select on storage.objects (latest earlier body: 20270112000007_sales_reports_dashboard.sql, "payment attachments").
-- No function is created or changed.

create index if not exists document_payments_attachment_idx on public.document_payments (company_id, attachment_path) where attachment_path is not null;
create index if not exists vouchers_attachment_idx on public.vouchers (company_id, attachment_path) where attachment_path is not null;

-- CHANGED: the permission test on the folder is replaced by "a document the caller can read names this object"
drop policy if exists payment_attachments_select on storage.objects;
create policy payment_attachments_select on storage.objects for select to authenticated
  using (bucket_id = 'payment-attachments' and (
        case when (storage.foldername(name))[1] ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
             then (exists (select 1 from public.document_payments p
                            where p.company_id = ((storage.foldername(name))[1])::uuid and p.attachment_path = name)
                   or exists (select 1 from public.vouchers v
                               where v.company_id = ((storage.foldername(name))[1])::uuid and v.attachment_path = name)
                   or exists (select 1 from public.sales_invoices i
                               where i.company_id = ((storage.foldername(name))[1])::uuid and i.status = 'draft'
                                 and i.draft_payments @> jsonb_build_array(jsonb_build_object('attachment_path', name))))
             else false end));
