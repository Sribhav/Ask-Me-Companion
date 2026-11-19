alter table public.media_authorizations
    add column if not exists event_id uuid references public.events(id) on delete cascade;

create index if not exists media_authorizations_event_idx
    on public.media_authorizations (event_id)
    where revoked_at is null;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
    'event-photos', 'event-photos', false, 5242880,
    array['image/jpeg', 'image/png', 'image/heic', 'image/heif']
)
on conflict (id) do update
set public = false,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "authorized people read event photos" on storage.objects;
create policy "authorized people read event photos"
on storage.objects for select to authenticated
using (
    bucket_id = 'event-photos'
    and exists (
        select 1
        from public.media_authorizations authz
        where authz.storage_object_path = name
          and authz.revoked_at is null
          and (authz.expires_at is null or authz.expires_at > now())
          and private.has_human_resident_capability(authz.resident_id, 'view_timeline')
    )
);
