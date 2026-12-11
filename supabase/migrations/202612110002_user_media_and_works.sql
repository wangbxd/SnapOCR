-- V0.5.3: Private user media bucket (avatars & works) and cloud works gallery table

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
    'user-media',
    'user-media',
    false,
    5242880,
    array['image/jpeg', 'image/png', 'image/webp']
)
on conflict (id) do update set
    public = excluded.public,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "snapocr_user_media_select" on storage.objects;
create policy "snapocr_user_media_select"
on storage.objects for select
to authenticated
using (
    bucket_id = 'user-media'
    and (storage.foldername(name))[1] in ('avatars', 'works')
    and (storage.foldername(name))[2] = auth.uid()::text
);

drop policy if exists "snapocr_user_media_insert" on storage.objects;
create policy "snapocr_user_media_insert"
on storage.objects for insert
to authenticated
with check (
    bucket_id = 'user-media'
    and (storage.foldername(name))[1] in ('avatars', 'works')
    and (storage.foldername(name))[2] = auth.uid()::text
);

drop policy if exists "snapocr_user_media_update" on storage.objects;
create policy "snapocr_user_media_update"
on storage.objects for update
to authenticated
using (
    bucket_id = 'user-media'
    and (storage.foldername(name))[1] in ('avatars', 'works')
    and (storage.foldername(name))[2] = auth.uid()::text
)
with check (
    bucket_id = 'user-media'
    and (storage.foldername(name))[1] in ('avatars', 'works')
    and (storage.foldername(name))[2] = auth.uid()::text
);

drop policy if exists "snapocr_user_media_delete" on storage.objects;
create policy "snapocr_user_media_delete"
on storage.objects for delete
to authenticated
using (
    bucket_id = 'user-media'
    and (storage.foldername(name))[1] in ('avatars', 'works')
    and (storage.foldername(name))[2] = auth.uid()::text
);

create table if not exists public.snapocr_user_works (
    id uuid primary key,
    user_id uuid not null references auth.users (id) on delete cascade,
    recognized_text text not null default '',
    edited_count integer not null default 0 check (edited_count >= 0),
    image_path text not null,
    created_at timestamptz not null default now()
);

create index if not exists snapocr_user_works_user_created_idx
    on public.snapocr_user_works (user_id, created_at desc);

alter table public.snapocr_user_works enable row level security;
revoke all on public.snapocr_user_works from public, anon;
grant select, insert, update, delete on public.snapocr_user_works to authenticated;

drop policy if exists "snapocr_user_works_select" on public.snapocr_user_works;
create policy "snapocr_user_works_select"
on public.snapocr_user_works for select
to authenticated
using (auth.uid() = user_id);

drop policy if exists "snapocr_user_works_insert" on public.snapocr_user_works;
create policy "snapocr_user_works_insert"
on public.snapocr_user_works for insert
to authenticated
with check (
    auth.uid() = user_id
    and image_path = ('works/' || auth.uid()::text || '/' || id::text || '.jpg')
);

drop policy if exists "snapocr_user_works_update" on public.snapocr_user_works;
create policy "snapocr_user_works_update"
on public.snapocr_user_works for update
to authenticated
using (auth.uid() = user_id)
with check (auth.uid() = user_id);

drop policy if exists "snapocr_user_works_delete" on public.snapocr_user_works;
create policy "snapocr_user_works_delete"
on public.snapocr_user_works for delete
to authenticated
using (auth.uid() = user_id);
