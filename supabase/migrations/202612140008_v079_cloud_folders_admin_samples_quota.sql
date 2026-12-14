-- V0.7.9: Cloud work folders, admin contribution sample query, and dynamic global/tiered contributor quotas

-- 1. Cloud works folder grouping (backward-compatible default '')
alter table public.snapocr_user_works
    add column if not exists folder_name text not null default '';

do $$
begin
    if not exists (
        select 1 from pg_constraint
        where conname = 'snapocr_user_works_folder_name_len_chk'
    ) then
        alter table public.snapocr_user_works
            add constraint snapocr_user_works_folder_name_len_chk
            check (char_length(folder_name) <= 60);
    end if;
end $$;

create index if not exists snapocr_user_works_user_folder_created_idx
    on public.snapocr_user_works (user_id, folder_name, created_at desc);

-- 2. Allow admins to read desensitized eval sample images in eval-samples bucket
drop policy if exists "snapocr_eval_samples_admin_select" on storage.objects;
create policy "snapocr_eval_samples_admin_select"
on storage.objects for select
to authenticated
using (
    bucket_id = 'eval-samples'
    and exists (
        select 1 from public.snapocr_admins a where a.user_id = auth.uid()
    )
);

-- 3. Dynamic contributor quota config (global uniform vs. tiered L1/L2/L3) & per-user tier/override
alter table public.snapocr_eval_invites
    drop constraint if exists snapocr_eval_invites_quota_per_month_check;
alter table public.snapocr_eval_invites
    add constraint snapocr_eval_invites_quota_per_month_check
    check (quota_per_month between 1 and 10000);

alter table public.snapocr_eval_invites
    add column if not exists contributor_tier text not null default 'L1';

do $$
begin
    if not exists (
        select 1 from pg_constraint
        where conname = 'snapocr_eval_invites_tier_chk'
    ) then
        alter table public.snapocr_eval_invites
            add constraint snapocr_eval_invites_tier_chk
            check (contributor_tier in ('L1', 'L2', 'L3'));
    end if;
end $$;

alter table public.snapocr_eval_invites
    add column if not exists custom_quota_override integer null;

do $$
begin
    if not exists (
        select 1 from pg_constraint
        where conname = 'snapocr_eval_invites_custom_quota_chk'
    ) then
        alter table public.snapocr_eval_invites
            add constraint snapocr_eval_invites_custom_quota_chk
            check (custom_quota_override is null or custom_quota_override between 1 and 10000);
    end if;
end $$;

create table if not exists public.snapocr_eval_quota_config (
    id integer primary key check (id = 1),
    allocation_mode text not null default 'global' check (allocation_mode in ('global', 'tiered')),
    global_quota integer not null default 200 check (global_quota between 1 and 10000),
    tier_quotas jsonb not null default '{"L1": 50, "L2": 150, "L3": 300}'::jsonb,
    updated_by uuid references auth.users (id) on delete set null,
    updated_at timestamptz not null default now()
);

alter table public.snapocr_eval_quota_config enable row level security;
revoke all on public.snapocr_eval_quota_config from public, anon, authenticated;

insert into public.snapocr_eval_quota_config (id, allocation_mode, global_quota, tier_quotas)
values (1, 'global', 200, '{"L1": 50, "L2": 150, "L3": 300}'::jsonb)
on conflict (id) do nothing;

-- Helper: resolve effective monthly quota for a given invite row
create or replace function public.snapocr_resolve_effective_quota(
    p_tier text,
    p_custom_override integer,
    p_fallback integer
)
returns integer
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    cfg public.snapocr_eval_quota_config%rowtype;
    tier_val integer;
begin
    if p_custom_override is not null and p_custom_override between 1 and 10000 then
        return p_custom_override;
    end if;

    select * into cfg from public.snapocr_eval_quota_config where id = 1;
    if not found then
        return greatest(1, least(10000, coalesce(p_fallback, 200)));
    end if;

    if cfg.allocation_mode = 'tiered' then
        tier_val := nullif(cfg.tier_quotas ->> coalesce(p_tier, 'L1'), '')::integer;
        if tier_val is not null and tier_val between 1 and 10000 then
            return tier_val;
        end if;
    end if;

    return greatest(1, least(10000, cfg.global_quota));
end;
$$;

revoke all on function public.snapocr_resolve_effective_quota(text, integer, integer) from public, anon, authenticated;

-- Upgrade invite status RPC to return resolved quota, tier & allocation_mode
create or replace function public.snapocr_get_eval_invite_status()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    owner_id uuid := auth.uid();
    inv public.snapocr_eval_invites%rowtype;
    req public.snapocr_eval_invite_requests%rowtype;
    cfg public.snapocr_eval_quota_config%rowtype;
    is_admin boolean := false;
    used_this_month integer := 0;
    eff_quota integer := 0;
begin
    if owner_id is null then
        return jsonb_build_object(
            'invited', false,
            'quota_per_month', 0,
            'used_this_month', 0,
            'is_admin', false,
            'request_status', 'none',
            'request_note', '',
            'contributor_tier', 'L1',
            'allocation_mode', 'global'
        );
    end if;

    select exists (
        select 1 from public.snapocr_admins a where a.user_id = owner_id
    ) into is_admin;

    select * into req
    from public.snapocr_eval_invite_requests
    where user_id = owner_id;

    select * into cfg
    from public.snapocr_eval_quota_config
    where id = 1;

    select * into inv
    from public.snapocr_eval_invites
    where user_id = owner_id
      and enabled = true;

    if not found then
        return jsonb_build_object(
            'invited', false,
            'quota_per_month', 0,
            'used_this_month', 0,
            'is_admin', is_admin,
            'request_status', coalesce(req.status, 'none'),
            'request_note', coalesce(req.review_note, ''),
            'contributor_tier', 'L1',
            'allocation_mode', coalesce(cfg.allocation_mode, 'global')
        );
    end if;

    select count(*) into used_this_month
    from public.snapocr_eval_samples
    where user_id = owner_id
      and status <> 'withdrawn'
      and created_at >= date_trunc('month', now());

    eff_quota := public.snapocr_resolve_effective_quota(inv.contributor_tier, inv.custom_quota_override, inv.quota_per_month);

    return jsonb_build_object(
        'invited', true,
        'quota_per_month', eff_quota,
        'used_this_month', used_this_month,
        'is_admin', is_admin,
        'request_status', coalesce(req.status, 'approved'),
        'request_note', coalesce(req.review_note, ''),
        'contributor_tier', coalesce(inv.contributor_tier, 'L1'),
        'allocation_mode', coalesce(cfg.allocation_mode, 'global')
    );
end;
$$;

revoke all on function public.snapocr_get_eval_invite_status() from public, anon;
grant execute on function public.snapocr_get_eval_invite_status() to authenticated;

-- 4. Admin RPC: Query contributed samples by time range, user info, scene, status, or all
create or replace function public.snapocr_admin_query_eval_samples(
    p_scene text default null,
    p_user_query text default null,
    p_status text default null,
    p_from_ts timestamptz default null,
    p_to_ts timestamptz default null,
    p_limit integer default 60
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    caller_id uuid := auth.uid();
    safe_limit integer := greatest(1, least(200, coalesce(p_limit, 60)));
    clean_scene text := nullif(btrim(coalesce(p_scene, '')), '');
    clean_user text := nullif(btrim(coalesce(p_user_query, '')), '');
    clean_status text := nullif(btrim(coalesce(p_status, '')), '');
    result jsonb;
begin
    if caller_id is null or not exists (select 1 from public.snapocr_admins a where a.user_id = caller_id) then
        raise exception 'Admin access required' using errcode = '42501';
    end if;

    select coalesce(jsonb_agg(row_obj), '[]'::jsonb) into result
    from (
        select jsonb_build_object(
            'id', s.id,
            'user_id', s.user_id,
            'user_email', coalesce(u.email, ''),
            'user_nickname', coalesce(
                nullif(btrim(coalesce(u.raw_user_meta_data ->> 'nickname', '')), ''),
                nullif(btrim(coalesce(u.raw_user_meta_data ->> 'full_name', '')), ''),
                nullif(btrim(coalesce(r.applicant_display, '')), ''),
                coalesce(u.email, left(s.user_id::text, 8))
            ),
            'contributor_tier', coalesce(inv.contributor_tier, 'L1'),
            'scene_tag', s.scene_tag,
            'source_crop_path', s.source_crop_path,
            'result_crop_path', s.result_crop_path,
            'original_text', s.original_text,
            'target_text', s.target_text,
            'engine_used', s.engine_used,
            'provider', s.provider,
            'model', s.model,
            'outcome', s.outcome,
            'style_note', s.style_note,
            'status', s.status,
            'session_history', coalesce(s.session_history, '[]'::jsonb),
            'created_at', s.created_at
        ) as row_obj
        from public.snapocr_eval_samples s
        left join auth.users u on u.id = s.user_id
        left join public.snapocr_eval_invite_requests r on r.user_id = s.user_id
        left join public.snapocr_eval_invites inv on inv.user_id = s.user_id
        where (clean_scene is null or clean_scene = 'all' or s.scene_tag = clean_scene)
          and (clean_status is null or clean_status = 'all' or s.status = clean_status)
          and (p_from_ts is null or s.created_at >= p_from_ts)
          and (p_to_ts is null or s.created_at <= p_to_ts)
          and (
              clean_user is null
              or s.user_id::text ilike '%' || clean_user || '%'
              or coalesce(u.email, '') ilike '%' || clean_user || '%'
              or coalesce(u.raw_user_meta_data ->> 'nickname', '') ilike '%' || clean_user || '%'
              or coalesce(u.raw_user_meta_data ->> 'full_name', '') ilike '%' || clean_user || '%'
              or coalesce(r.applicant_display, '') ilike '%' || clean_user || '%'
          )
        order by s.created_at desc
        limit safe_limit
    ) sub;

    return result;
end;
$$;

revoke all on function public.snapocr_admin_query_eval_samples(text, text, text, timestamptz, timestamptz, integer) from public, anon;
grant execute on function public.snapocr_admin_query_eval_samples(text, text, text, timestamptz, timestamptz, integer) to authenticated;

-- 5. Admin RPC: Get quota config & contributor roster
create or replace function public.snapocr_admin_get_quota_config()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    caller_id uuid := auth.uid();
    cfg public.snapocr_eval_quota_config%rowtype;
    members jsonb;
begin
    if caller_id is null or not exists (select 1 from public.snapocr_admins a where a.user_id = caller_id) then
        raise exception 'Admin access required' using errcode = '42501';
    end if;

    select * into cfg from public.snapocr_eval_quota_config where id = 1;

    select coalesce(jsonb_agg(row_obj), '[]'::jsonb) into members
    from (
        select jsonb_build_object(
            'user_id', inv.user_id,
            'email', coalesce(u.email, ''),
            'nickname', coalesce(
                nullif(btrim(coalesce(u.raw_user_meta_data ->> 'nickname', '')), ''),
                nullif(btrim(coalesce(u.raw_user_meta_data ->> 'full_name', '')), ''),
                nullif(btrim(coalesce(r.applicant_display, '')), ''),
                coalesce(u.email, left(inv.user_id::text, 8))
            ),
            'enabled', inv.enabled,
            'contributor_tier', coalesce(inv.contributor_tier, 'L1'),
            'custom_quota_override', inv.custom_quota_override,
            'effective_quota', public.snapocr_resolve_effective_quota(inv.contributor_tier, inv.custom_quota_override, inv.quota_per_month),
            'used_this_month', (
                select count(*) from public.snapocr_eval_samples s
                where s.user_id = inv.user_id
                  and s.status <> 'withdrawn'
                  and s.created_at >= date_trunc('month', now())
            )
        ) as row_obj
        from public.snapocr_eval_invites inv
        left join auth.users u on u.id = inv.user_id
        left join public.snapocr_eval_invite_requests r on r.user_id = inv.user_id
        order by inv.created_at desc
    ) sub;

    return jsonb_build_object(
        'allocation_mode', coalesce(cfg.allocation_mode, 'global'),
        'global_quota', coalesce(cfg.global_quota, 200),
        'tier_quotas', coalesce(cfg.tier_quotas, '{"L1": 50, "L2": 150, "L3": 300}'::jsonb),
        'updated_at', cfg.updated_at,
        'contributors', members
    );
end;
$$;

revoke all on function public.snapocr_admin_get_quota_config() from public, anon;
grant execute on function public.snapocr_admin_get_quota_config() to authenticated;

-- 6. Admin RPC: Update global / tiered quota policy and sync snapocr_eval_invites.quota_per_month
create or replace function public.snapocr_admin_update_quota_config(
    p_allocation_mode text,
    p_global_quota integer,
    p_tier_quotas jsonb default '{"L1": 50, "L2": 150, "L3": 300}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    caller_id uuid := auth.uid();
    clean_mode text := case when p_allocation_mode = 'tiered' then 'tiered' else 'global' end;
    clean_global integer := greatest(1, least(10000, coalesce(p_global_quota, 200)));
    l1 integer := greatest(1, least(10000, coalesce(nullif(p_tier_quotas ->> 'L1', '')::integer, 50)));
    l2 integer := greatest(1, least(10000, coalesce(nullif(p_tier_quotas ->> 'L2', '')::integer, 150)));
    l3 integer := greatest(1, least(10000, coalesce(nullif(p_tier_quotas ->> 'L3', '')::integer, 300)));
    normalized_tiers jsonb := jsonb_build_object('L1', l1, 'L2', l2, 'L3', l3);
begin
    if caller_id is null or not exists (select 1 from public.snapocr_admins a where a.user_id = caller_id) then
        raise exception 'Admin access required' using errcode = '42501';
    end if;

    insert into public.snapocr_eval_quota_config (id, allocation_mode, global_quota, tier_quotas, updated_by, updated_at)
    values (1, clean_mode, clean_global, normalized_tiers, caller_id, now())
    on conflict (id) do update
    set allocation_mode = excluded.allocation_mode,
        global_quota = excluded.global_quota,
        tier_quotas = excluded.tier_quotas,
        updated_by = excluded.updated_by,
        updated_at = excluded.updated_at;

    -- Sync materialized quota_per_month so existing RLS insert checks immediately enforce the new rule
    update public.snapocr_eval_invites
    set quota_per_month = public.snapocr_resolve_effective_quota(contributor_tier, custom_quota_override, quota_per_month);

    return public.snapocr_admin_get_quota_config();
end;
$$;

revoke all on function public.snapocr_admin_update_quota_config(text, integer, jsonb) from public, anon;
grant execute on function public.snapocr_admin_update_quota_config(text, integer, jsonb) to authenticated;

-- 7. Admin RPC: Set individual contributor tier & optional custom quota override
create or replace function public.snapocr_admin_set_contributor_tier(
    p_user_id uuid,
    p_tier text,
    p_custom_quota integer default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    caller_id uuid := auth.uid();
    clean_tier text := case when p_tier in ('L1', 'L2', 'L3') then p_tier else 'L1' end;
    clean_override integer := case
        when p_custom_quota is null or p_custom_quota <= 0 then null
        else greatest(1, least(10000, p_custom_quota))
    end;
begin
    if caller_id is null or not exists (select 1 from public.snapocr_admins a where a.user_id = caller_id) then
        raise exception 'Admin access required' using errcode = '42501';
    end if;

    update public.snapocr_eval_invites
    set contributor_tier = clean_tier,
        custom_quota_override = clean_override,
        quota_per_month = public.snapocr_resolve_effective_quota(clean_tier, clean_override, quota_per_month)
    where user_id = p_user_id;

    if not found then
        raise exception 'Contributor invite not found' using errcode = 'P0002';
    end if;

    return public.snapocr_admin_get_quota_config();
end;
$$;

revoke all on function public.snapocr_admin_set_contributor_tier(uuid, text, integer) from public, anon;
grant execute on function public.snapocr_admin_set_contributor_tier(uuid, text, integer) to authenticated;
