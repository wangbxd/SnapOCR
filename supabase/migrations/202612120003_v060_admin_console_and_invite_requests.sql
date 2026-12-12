-- V0.6.0 Admin Console: Admin allowlist, contributor invite applications & Agent upgrade logs

-- 1. Admin allowlist (server-side maintained; users may only read own row)
create table if not exists public.snapocr_admins (
    user_id uuid primary key references auth.users (id) on delete cascade,
    role text not null default 'admin',
    created_at timestamptz not null default now()
);

alter table public.snapocr_admins enable row level security;
revoke all on public.snapocr_admins from public, anon, authenticated;
grant select on public.snapocr_admins to authenticated;

drop policy if exists "snapocr_admins_select_own" on public.snapocr_admins;
create policy "snapocr_admins_select_own"
on public.snapocr_admins for select
to authenticated
using (auth.uid() = user_id);

-- 2. Contributor invite applications (users apply in "My Contributions", admin approves in App)
create table if not exists public.snapocr_eval_invite_requests (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null unique references auth.users (id) on delete cascade,
    applicant_display text not null default '' check (char_length(applicant_display) <= 120),
    reason text not null default '' check (char_length(reason) <= 300),
    status text not null default 'pending' check (status in ('pending', 'approved', 'rejected')),
    review_note text not null default '' check (char_length(review_note) <= 200),
    reviewed_by uuid references auth.users (id) on delete set null,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now()
);

create index if not exists snapocr_eval_invite_requests_status_idx
    on public.snapocr_eval_invite_requests (status, updated_at desc);

alter table public.snapocr_eval_invite_requests enable row level security;
revoke all on public.snapocr_eval_invite_requests from public, anon, authenticated;
grant select on public.snapocr_eval_invite_requests to authenticated;

drop policy if exists "snapocr_eval_invite_requests_select_own" on public.snapocr_eval_invite_requests;
create policy "snapocr_eval_invite_requests_select_own"
on public.snapocr_eval_invite_requests for select
to authenticated
using (auth.uid() = user_id);

-- 3. Agent upgrade & auto-tune detailed logs (visible to admins only via RPC)
create table if not exists public.snapocr_agent_upgrade_logs (
    id uuid primary key default gen_random_uuid(),
    created_at timestamptz not null default now(),
    trigger_source text not null default 'github_actions' check (char_length(trigger_source) <= 64),
    baseline_version text not null default '',
    candidate_version text not null default '',
    rollout_stage text not null default '',
    tuned_scenes text[] not null default array[]::text[],
    sample_count integer not null default 0,
    summary text not null default '' check (char_length(summary) <= 2000),
    diff_json jsonb not null default '{}'::jsonb,
    status text not null default 'published_canary' check (char_length(status) <= 64)
);

create index if not exists snapocr_agent_upgrade_logs_created_idx
    on public.snapocr_agent_upgrade_logs (created_at desc);

alter table public.snapocr_agent_upgrade_logs enable row level security;
revoke all on public.snapocr_agent_upgrade_logs from public, anon, authenticated;

-- 4. Upgrade invite status RPC to include is_admin & application status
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
    is_admin boolean := false;
    used_this_month integer := 0;
begin
    if owner_id is null then
        return jsonb_build_object(
            'invited', false,
            'quota_per_month', 0,
            'used_this_month', 0,
            'is_admin', false,
            'request_status', 'none',
            'request_note', ''
        );
    end if;

    select exists (
        select 1 from public.snapocr_admins a where a.user_id = owner_id
    ) into is_admin;

    select * into req
    from public.snapocr_eval_invite_requests
    where user_id = owner_id;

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
            'request_note', coalesce(req.review_note, '')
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
        'used_this_month', used_this_month,
        'is_admin', is_admin,
        'request_status', coalesce(req.status, 'approved'),
        'request_note', coalesce(req.review_note, '')
    );
end;
$$;

revoke all on function public.snapocr_get_eval_invite_status() from public, anon;
grant execute on function public.snapocr_get_eval_invite_status() to authenticated;

-- 5. RPC: Regular user submits application to become a contributor
create or replace function public.snapocr_request_eval_invite(
    p_reason text default '',
    p_applicant_display text default ''
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    owner_id uuid := auth.uid();
    already_invited boolean := false;
    display_label text;
    clean_reason text;
    saved public.snapocr_eval_invite_requests%rowtype;
begin
    if owner_id is null then
        raise exception 'Login required' using errcode = '42501';
    end if;

    select exists (
        select 1 from public.snapocr_eval_invites
        where user_id = owner_id and enabled = true
    ) into already_invited;

    if already_invited then
        return jsonb_build_object('status', 'approved', 'message', '当前账号已是受邀贡献用户。');
    end if;

    display_label := left(trim(coalesce(p_applicant_display, '')), 120);
    if display_label = '' then
        select coalesce(
            nullif(raw_user_meta_data->>'nickname', ''),
            nullif(phone, ''),
            nullif(email, ''),
            left(id::text, 8)
        ) into display_label
        from auth.users where id = owner_id;
    end if;

    clean_reason := left(trim(coalesce(p_reason, '')), 300);

    insert into public.snapocr_eval_invite_requests (user_id, applicant_display, reason, status, review_note, updated_at)
    values (owner_id, coalesce(display_label, ''), clean_reason, 'pending', '', now())
    on conflict (user_id) do update set
        applicant_display = excluded.applicant_display,
        reason = excluded.reason,
        status = 'pending',
        review_note = '',
        reviewed_by = null,
        updated_at = now()
    returning * into saved;

    return jsonb_build_object(
        'request_id', saved.id,
        'status', saved.status,
        'message', '申请已提交，请等待管理员审批。'
    );
end;
$$;

revoke all on function public.snapocr_request_eval_invite(text, text) from public, anon;
grant execute on function public.snapocr_request_eval_invite(text, text) to authenticated;

-- 6. Admin RPC: Fetch full overview (invite requests + upgrade logs + policies + pending sample counts)
create or replace function public.snapocr_admin_overview()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    owner_id uuid := auth.uid();
    is_admin boolean := false;
    requests_json jsonb;
    logs_json jsonb;
    policies_json jsonb;
    pending_counts_json jsonb;
begin
    if owner_id is null then
        raise exception 'Login required' using errcode = '42501';
    end if;

    select exists (select 1 from public.snapocr_admins where user_id = owner_id) into is_admin;
    if not is_admin then
        raise exception 'Admin permission required' using errcode = '42501';
    end if;

    select coalesce(jsonb_agg(to_jsonb(r) order by case r.status when 'pending' then 0 else 1 end, r.updated_at desc), '[]'::jsonb)
    into requests_json
    from (
        select
            req.id,
            req.user_id,
            req.applicant_display,
            coalesce(u.phone, u.email, '') as account_contact,
            req.reason,
            req.status,
            req.review_note,
            req.created_at,
            req.updated_at
        from public.snapocr_eval_invite_requests req
        left join auth.users u on u.id = req.user_id
        order by case req.status when 'pending' then 0 else 1 end, req.updated_at desc
        limit 50
    ) r;

    select coalesce(jsonb_agg(to_jsonb(l) order by l.created_at desc), '[]'::jsonb)
    into logs_json
    from (
        select
            id,
            created_at,
            trigger_source,
            baseline_version,
            candidate_version,
            rollout_stage,
            tuned_scenes,
            sample_count,
            summary,
            diff_json,
            status
        from public.snapocr_agent_upgrade_logs
        order by created_at desc
        limit 30
    ) l;

    select coalesce(jsonb_agg(to_jsonb(p) order by p.published_at desc), '[]'::jsonb)
    into policies_json
    from (
        select
            version,
            min_client_version,
            rollout_stage,
            rollback_to,
            published_at,
            notes,
            policy_json
        from public.snapocr_agent_policies
        order by published_at desc
        limit 15
    ) p;

    select coalesce(jsonb_object_agg(scene_tag, cnt), '{}'::jsonb)
    into pending_counts_json
    from (
        select scene_tag, count(*)::integer as cnt
        from public.snapocr_eval_samples
        where status = 'pending_review'
        group by scene_tag
    ) c;

    return jsonb_build_object(
        'requests', requests_json,
        'upgrade_logs', logs_json,
        'policies', policies_json,
        'pending_sample_counts', pending_counts_json
    );
end;
$$;

revoke all on function public.snapocr_admin_overview() from public, anon;
grant execute on function public.snapocr_admin_overview() to authenticated;

-- 7. Admin RPC: Approve or reject contributor invite application
create or replace function public.snapocr_admin_review_invite_request(
    p_request_id uuid,
    p_approve boolean,
    p_quota integer default 30,
    p_note text default ''
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    owner_id uuid := auth.uid();
    is_admin boolean := false;
    req public.snapocr_eval_invite_requests%rowtype;
    safe_quota integer := greatest(1, least(500, coalesce(p_quota, 30)));
    clean_note text := left(trim(coalesce(p_note, '')), 200);
begin
    if owner_id is null then
        raise exception 'Login required' using errcode = '42501';
    end if;

    select exists (select 1 from public.snapocr_admins where user_id = owner_id) into is_admin;
    if not is_admin then
        raise exception 'Admin permission required' using errcode = '42501';
    end if;

    select * into req
    from public.snapocr_eval_invite_requests
    where id = p_request_id
    for update;

    if not found then
        raise exception 'Application not found' using errcode = 'P0002';
    end if;

    if p_approve then
        insert into public.snapocr_eval_invites (user_id, enabled, quota_per_month)
        values (req.user_id, true, safe_quota)
        on conflict (user_id) do update set
            enabled = true,
            quota_per_month = excluded.quota_per_month;

        update public.snapocr_eval_invite_requests
        set status = 'approved',
            review_note = clean_note,
            reviewed_by = owner_id,
            updated_at = now()
        where id = p_request_id;
    else
        update public.snapocr_eval_invite_requests
        set status = 'rejected',
            review_note = clean_note,
            reviewed_by = owner_id,
            updated_at = now()
        where id = p_request_id;
    end if;

    return jsonb_build_object(
        'request_id', p_request_id,
        'approved', p_approve,
        'quota_per_month', safe_quota
    );
end;
$$;

revoke all on function public.snapocr_admin_review_invite_request(uuid, boolean, integer, text) from public, anon;
grant execute on function public.snapocr_admin_review_invite_request(uuid, boolean, integer, text) to authenticated;

-- 8. Admin RPC: Promote canary policy to production or roll back a policy
create or replace function public.snapocr_admin_set_policy_stage(
    p_version text,
    p_stage text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    owner_id uuid := auth.uid();
    is_admin boolean := false;
    target_policy public.snapocr_agent_policies%rowtype;
begin
    if owner_id is null then
        raise exception 'Login required' using errcode = '42501';
    end if;

    select exists (select 1 from public.snapocr_admins where user_id = owner_id) into is_admin;
    if not is_admin then
        raise exception 'Admin permission required' using errcode = '42501';
    end if;

    if p_stage not in ('canary_invited', 'production', 'rolled_back') then
        raise exception 'Invalid target stage' using errcode = '22023';
    end if;

    update public.snapocr_agent_policies
    set rollout_stage = p_stage,
        published_at = now()
    where version = p_version
    returning * into target_policy;

    if not found then
        raise exception 'Policy version not found' using errcode = 'P0002';
    end if;

    insert into public.snapocr_agent_upgrade_logs (
        trigger_source,
        baseline_version,
        candidate_version,
        rollout_stage,
        tuned_scenes,
        sample_count,
        summary,
        diff_json,
        status
    )
    values (
        'admin_app',
        coalesce(target_policy.rollback_to, ''),
        target_policy.version,
        p_stage,
        array[]::text[],
        0,
        '管理员在手机端将策略 v' || target_policy.version || ' 状态调整为 ' || p_stage,
        target_policy.policy_json,
        case p_stage
            when 'production' then 'promoted_production'
            when 'rolled_back' then 'rolled_back'
            else 'published_canary'
        end
    );

    return jsonb_build_object(
        'version', target_policy.version,
        'rollout_stage', target_policy.rollout_stage
    );
end;
$$;

revoke all on function public.snapocr_admin_set_policy_stage(text, text) from public, anon;
grant execute on function public.snapocr_admin_set_policy_stage(text, text) to authenticated;

-- 9. Update full account deletion RPC to also clear invite requests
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
        'deleted_requests', deleted_requests,
        'deleted_storage_objects', deleted_objects
    );
end;
$$;

revoke all on function public.snapocr_delete_account_data() from public, anon;
grant execute on function public.snapocr_delete_account_data() to authenticated;

-- Seed initial baseline log entry so Admin Console has immediate audit visibility
insert into public.snapocr_agent_upgrade_logs (
    trigger_source,
    baseline_version,
    candidate_version,
    rollout_stage,
    tuned_scenes,
    sample_count,
    summary,
    diff_json,
    status
)
select
    'system_seed',
    '',
    p.version,
    p.rollout_stage,
    array['document', 'embossed', 'curved_pack', 'receipt', 'signage', 'translation'],
    0,
    '初始化 V0.6.0 轻量编排 Agent 正式基线策略（6 场景全覆盖）',
    p.policy_json,
    'promoted_production'
from public.snapocr_agent_policies p
where p.version = '2026.12.1'
  and not exists (
      select 1 from public.snapocr_agent_upgrade_logs where candidate_version = '2026.12.1' and trigger_source = 'system_seed'
  );
