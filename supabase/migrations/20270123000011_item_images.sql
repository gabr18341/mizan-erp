-- T009 PR B, 2: where the items' images are kept (حاوية صور الأصناف).
--
-- Decisions
--   A. A PRIVATE bucket item-images: 300 KB (307200 bytes) a file, image/webp, image/jpeg, image/png. No SVG (it can carry a script).
--   B. An object is named <company_id>/items/<item_id>/<uuid>.(webp|jpg|png). Insert: who manages the items of that company, for an item of it. Select:
--      any active member of that company, as the items' own rows. A name of another shape is denied (the case keeps the cast from being tried on it).
--   C. Append-only, as company-logos (20270113000020): no update and no delete policy. A replaced image's objects stay in the bucket.
--   D. mfa_aal2 (20270121000008) covers every object of storage.objects, these too.
-- No new function.
set local lock_timeout = '5s';

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('item-images', 'item-images', false, 307200, array['image/webp', 'image/jpeg', 'image/png'])
on conflict (id) do nothing;

drop policy if exists item_images_insert on storage.objects;
create policy item_images_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'item-images' and (
        case when name ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/items/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(webp|jpg|png)$'
             then private.has_permission(((storage.foldername(name))[1])::uuid, 'inventory.items.manage')
                  and exists (select 1 from public.items i
                               where i.company_id = ((storage.foldername(name))[1])::uuid and i.id = ((storage.foldername(name))[3])::uuid)
             else false end));

drop policy if exists item_images_select on storage.objects;
create policy item_images_select on storage.objects for select to authenticated
  using (bucket_id = 'item-images' and (
        case when (storage.foldername(name))[1] ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
             then private.is_member(((storage.foldername(name))[1])::uuid)
             else false end));
