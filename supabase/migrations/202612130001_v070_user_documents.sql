-- V0.7.0 Stage 3: My Documents & ID scanning — optional manual cloud backup + full account deletion
-- Privacy rule: documents are never auto-uploaded. Clients only upload after explicit per-document user confirmation.

-- 1. Private storage bucket for user documents (PDF + cover JPEG, 10 MB per object)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
    'user-documents',
    'user-documents',
    false,
    10485760,
    array['application/pdf', 'image/jpeg']
)
on conflict (id) do update set
    public = excluded.public,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "snapocr_user_documents_obj_select" on storage.objects;
create policy "snapocr_user_documents_obj_select"
on storage.objects for select
to authenticated
using (
    bucket_id = 'user-documents'
    and (storage.foldername(name))[1] = 'docs'
    and lower((storage.foldername(name))[2]) = lower(auth.uid()::text)
);

drop policy if exists "snapocr_user_documents_obj_insert" on storage.objects;
create policy "snapocr_user_documents_obj_insert"
on storage.objects for insert
to authenticated
with check (
    bucket_id = 'user-documents'
    and (storage.foldername(name))[1] = 'docs'
    and lower((storage.foldername(name))[2]) = lower(auth.uid()::text)
);

drop policy if exists "snapocr_user_documents_obj_update" on storage.objects;
create policy "snapocr_user_documents_obj_update"
on storage.objects for update
to authenticated
using (
    bucket_id = 'user-documents'
    and (storage.foldername(name))[1] = 'docs'
    and lower((storage.foldername(name))[2]) = lower(auth.uid()::text)
)
with check (
    bucket_id = 'user-documents'
    and (storage.foldername(name))[1] = 'docs'
    and lower((storage.foldername(name))[2]) = lower(auth.uid()::text)
);

drop policy if exists "snapocr_user_documents_obj_delete" on storage.objects;
create policy "snapocr_user_documents_obj_delete"
on storage.objects for delete
to authenticated
using (
    bucket_id = 'user-documents'
    and (storage.foldername(name))[1] = 'docs'
    and lower((storage.foldername(name))[2]) = lower(auth.uid()::text)
);

-- 2. Cloud document metadata table
create table if not exists public.snapocr_user_documents (
    id uuid primary key,
    user_id uuid not null references auth.users (id) on delete cascade,
    title text not null check (char_length(title) between 1 and 80),
    category text not null check (category in ('idCard', 'contract', 'receipt', 'note')),
    page_count integer not null default 1 check (page_count between 1 and 100),
    ocr_text text not null default '' check (char_length(ocr_text) <= 20000),
    has_watermark boolean not null default false,
    pdf_path text not null,
    cover_path text not null,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now()
);

create index if not exists snapocr_user_documents_user_updated_idx
    on public.snapocr_user_documents (user_id, updated_at desc);

alter table public.snapocr_user_documents enable row level security;
revoke all on public.snapocr_user_documents from public, anon;
grant select, insert, update, delete on public.snapocr_user_documents to authenticated;

drop policy if exists "snapocr_user_documents_select" on public.snapocr_user_documents;
create policy "snapocr_user_documents_select"
on public.snapocr_user_documents for select
to authenticated
using (auth.uid() = user_id);

drop policy if exists "snapocr_user_documents_insert" on public.snapocr_user_documents;
create policy "snapocr_user_documents_insert"
on public.snapocr_user_documents for insert
to authenticated
with check (
    auth.uid() = user_id
    and pdf_path = ('docs/' || lower(auth.uid()::text) || '/' || lower(id::text) || '.pdf')
    and cover_path = ('docs/' || lower(auth.uid()::text) || '/' || lower(id::text) || '_cover.jpg')
);

drop policy if exists "snapocr_user_documents_update" on public.snapocr_user_documents;
create policy "snapocr_user_documents_update"
on public.snapocr_user_documents for update
to authenticated
using (auth.uid() = user_id)
with check (
    auth.uid() = user_id
    and pdf_path = ('docs/' || lower(auth.uid()::text) || '/' || lower(id::text) || '.pdf')
    and cover_path = ('docs/' || lower(auth.uid()::text) || '/' || lower(id::text) || '_cover.jpg')
);

drop policy if exists "snapocr_user_documents_delete" on public.snapocr_user_documents;
create policy "snapocr_user_documents_delete"
on public.snapocr_user_documents for delete
to authenticated
using (auth.uid() = user_id);

-- 3. Extend full account deletion RPC to also purge cloud documents
create or replace function public.snapocr_delete_account_data()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    owner_id uuid := auth.uid();
    uid_text text;
    deleted_prefs integer := 0;
    deleted_works integer := 0;
    deleted_samples integer := 0;
    deleted_invites integer := 0;
    deleted_requests integer := 0;
    deleted_documents integer := 0;
    deleted_objects integer := 0;
begin
    if owner_id is null then
        raise exception 'Login required' using errcode = '42501';
    end if;

    uid_text := lower(owner_id::text);

    delete from public.snapocr_account_edit_preferences where user_id = owner_id;
    get diagnostics deleted_prefs = row_count;

    delete from public.snapocr_user_works where user_id = owner_id;
    get diagnostics deleted_works = row_count;

    delete from public.snapocr_eval_samples where user_id = owner_id;
    get diagnostics deleted_samples = row_count;

    delete from public.snapocr_eval_invites where user_id = owner_id;
    get diagnostics deleted_invites = row_count;

    delete from public.snapocr_eval_invite_requests where user_id = owner_id;
    get diagnostics deleted_requests = row_count;

    delete from public.snapocr_user_documents where user_id = owner_id;
    get diagnostics deleted_documents = row_count;

    delete from storage.objects
    where (
        bucket_id = 'user-media'
        and (
            lower(name) like ('avatars/' || uid_text || '/%')
            or lower(name) like ('works/' || uid_text || '/%')
        )
    ) or (
        bucket_id = 'eval-samples'
        and lower(name) like ('samples/' || uid_text || '/%')
    ) or (
        bucket_id = 'user-documents'
        and lower(name) like ('docs/' || uid_text || '/%')
    );
    get diagnostics deleted_objects = row_count;

    return jsonb_build_object(
        'deleted_preferences', deleted_prefs,
        'deleted_works', deleted_works,
        'deleted_samples', deleted_samples,
        'deleted_invites', deleted_invites,
        'deleted_requests', deleted_requests,
        'deleted_documents', deleted_documents,
        'deleted_storage_objects', deleted_objects
    );
end;
$$;

revoke all on function public.snapocr_delete_account_data() from public, anon;
grant execute on function public.snapocr_delete_account_data() to authenticated;
