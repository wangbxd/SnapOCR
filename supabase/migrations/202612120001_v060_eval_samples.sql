-- V0.6.0 Stage 1: Invited eval sample contribution, withdrawal & full cloud account data deletion

-- 1. Private storage bucket for minimal cropped evaluation samples (2 MB limit)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
    'eval-samples',
    'eval-samples',
    false,
    2097152,
    array['image/jpeg', 'image/png', 'image/webp']
)
on conflict (id) do update set
    public = excluded.public,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

-- 2. Invited contributor allowlist (maintained server-side; users can only read their own status)
create table if not exists public.snapocr_eval_invites (
    user_id uuid primary key references auth.users (id) on delete cascade,
    enabled boolean not null default true,
    quota_per_month integer not null default 30 check (quota_per_month between 1 and 500),
    created_at timestamptz not null default now()
);

alter table public.snapocr_eval_invites enable row level security;
revoke all on public.snapocr_eval_invites from public, anon, authenticated;
grant select on public.snapocr_eval_invites to authenticated;

drop policy if exists "snapocr_eval_invites_select_own" on public.snapocr_eval_invites;
create policy "snapocr_eval_invites_select_own"
on public.snapocr_eval_invites for select
to authenticated
using (auth.uid() = user_id);

-- 3. Contributed desensitized evaluation samples table
create table if not exists public.snapocr_eval_samples (
    id uuid primary key,
    user_id uuid not null references auth.users (id) on delete cascade,
    scene_tag text not null check (scene_tag in ('document', 'embossed', 'curved_pack', 'receipt', 'signage', 'translation')),
    source_crop_path text not null,
    result_crop_path text,
    original_text text not null default '' check (char_length(original_text) <= 500),
    target_text text not null default '' check (char_length(target_text) <= 500),
    engine_used text not null default 'ai' check (engine_used in ('ai', 'local', 'ai_translation')),
    provider text not null default '' check (char_length(provider) <= 64),
    model text not null default '' check (char_length(model) <= 96 and model !~* '^sk-' and model !~* 'https?://'),
    outcome text not null check (outcome in ('success', 'style_mismatch', 'wrong_text', 'failed')),
    style_note text not null default '' check (char_length(style_note) <= 300),
    consent_version text not null default 'v0.6.0' check (char_length(consent_version) <= 32),
    status text not null default 'pending_review' check (status in ('pending_review', 'approved', 'rejected', 'withdrawn')),
    created_at timestamptz not null default now(),
    withdrawn_at timestamptz
);

create index if not exists snapocr_eval_samples_user_created_idx
    on public.snapocr_eval_samples (user_id, created_at desc);

create index if not exists snapocr_eval_samples_scene_status_idx
    on public.snapocr_eval_samples (scene_tag, status, created_at desc);

alter table public.snapocr_eval_samples enable row level security;
revoke all on public.snapocr_eval_samples from public, anon, authenticated;
grant select, insert on public.snapocr_eval_samples to authenticated;

drop policy if exists "snapocr_eval_samples_select_own" on public.snapocr_eval_samples;
create policy "snapocr_eval_samples_select_own"
on public.snapocr_eval_samples for select
to authenticated
using (auth.uid() = user_id);

drop policy if exists "snapocr_eval_samples_insert_invited" on public.snapocr_eval_samples;
create policy "snapocr_eval_samples_insert_invited"
on public.snapocr_eval_samples for insert
to authenticated
with check (
    auth.uid() = user_id
    and status = 'pending_review'
    and withdrawn_at is null
    and source_crop_path like ('samples/' || lower(auth.uid()::text) || '/' || lower(id::text) || '_source.%')
    and (
        result_crop_path is null
        or result_crop_path like ('samples/' || lower(auth.uid()::text) || '/' || lower(id::text) || '_result.%')
    )
    and exists (
        select 1
        from public.snapocr_eval_invites inv
        where inv.user_id = auth.uid()
          and inv.enabled = true
          and (
              select count(*)
              from public.snapocr_eval_samples s
              where s.user_id = auth.uid()
                and s.status <> 'withdrawn'
                and s.created_at >= date_trunc('month', now())
          ) < inv.quota_per_month
    )
);

-- 4. Storage RLS policies for eval-samples bucket
drop policy if exists "snapocr_eval_samples_obj_select" on storage.objects;
create policy "snapocr_eval_samples_obj_select"
on storage.objects for select
to authenticated
using (
    bucket_id = 'eval-samples'
    and (storage.foldername(name))[1] = 'samples'
    and lower((storage.foldername(name))[2]) = lower(auth.uid()::text)
);

drop policy if exists "snapocr_eval_samples_obj_insert" on storage.objects;
create policy "snapocr_eval_samples_obj_insert"
on storage.objects for insert
to authenticated
with check (
    bucket_id = 'eval-samples'
    and (storage.foldername(name))[1] = 'samples'
    and lower((storage.foldername(name))[2]) = lower(auth.uid()::text)
    and exists (
        select 1
        from public.snapocr_eval_invites inv
        where inv.user_id = auth.uid()
          and inv.enabled = true
    )
);

drop policy if exists "snapocr_eval_samples_obj_delete" on storage.objects;
create policy "snapocr_eval_samples_obj_delete"
on storage.objects for delete
to authenticated
using (
    bucket_id = 'eval-samples'
    and (storage.foldername(name))[1] = 'samples'
    and lower((storage.foldername(name))[2]) = lower(auth.uid()::text)
);

-- 5. RPC: Check current user's invite & monthly quota status
create or replace function public.snapocr_get_eval_invite_status()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    owner_id uuid := auth.uid();
    inv public.snapocr_eval_invites%rowtype;
    used_this_month integer := 0;
begin
    if owner_id is null then
        return jsonb_build_object(
            'invited', false,
            'quota_per_month', 0,
            'used_this_month', 0
        );
    end if;

    select * into inv
    from public.snapocr_eval_invites
    where user_id = owner_id
      and enabled = true;

    if not found then
        return jsonb_build_object(
            'invited', false,
            'quota_per_month', 0,
            'used_this_month', 0
        );
    end if;

    select count(*) into used_this_month
    from public.snapocr_eval_samples
    where user_id = owner_id
      and status <> 'withdrawn'
      and created_at >= date_trunc('month', now());

    return jsonb_build_object(
        'invited', true,
        'quota_per_month', inv.quota_per_month,
        'used_this_month', used_this_month
    );
end;
$$;

revoke all on function public.snapocr_get_eval_invite_status() from public, anon;
grant execute on function public.snapocr_get_eval_invite_status() to authenticated;

-- 6. RPC: Withdraw a single contributed sample (marks withdrawn, scrubs text & removes storage objects)
create or replace function public.snapocr_withdraw_eval_sample(p_sample_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    owner_id uuid := auth.uid();
    target_row public.snapocr_eval_samples%rowtype;
    deleted_files integer := 0;
begin
    if owner_id is null then
        raise exception 'Login required' using errcode = '42501';
    end if;

    select * into target_row
    from public.snapocr_eval_samples
    where id = p_sample_id
      and user_id = owner_id
    for update;

    if not found then
        raise exception 'Sample not found' using errcode = 'P0002';
    end if;

    delete from storage.objects
    where bucket_id = 'eval-samples'
      and name in (target_row.source_crop_path, coalesce(target_row.result_crop_path, ''));
    get diagnostics deleted_files = row_count;

    update public.snapocr_eval_samples
    set status = 'withdrawn',
        withdrawn_at = coalesce(withdrawn_at, now()),
        original_text = '',
        target_text = '',
        style_note = '',
        source_crop_path = '',
        result_crop_path = null
    where id = p_sample_id
      and user_id = owner_id;

    return jsonb_build_object(
        'sample_id', p_sample_id,
        'status', 'withdrawn',
        'deleted_files', deleted_files
    );
end;
$$;

revoke all on function public.snapocr_withdraw_eval_sample(uuid) from public, anon;
grant execute on function public.snapocr_withdraw_eval_sample(uuid) to authenticated;

-- 7. RPC: Full cloud account data deletion (preferences, works, eval samples, invites, private storage objects)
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
    );
    get diagnostics deleted_objects = row_count;

    return jsonb_build_object(
        'deleted_preferences', deleted_prefs,
        'deleted_works', deleted_works,
        'deleted_samples', deleted_samples,
        'deleted_invites', deleted_invites,
        'deleted_storage_objects', deleted_objects
    );
end;
$$;

revoke all on function public.snapocr_delete_account_data() from public, anon;
grant execute on function public.snapocr_delete_account_data() to authenticated;
