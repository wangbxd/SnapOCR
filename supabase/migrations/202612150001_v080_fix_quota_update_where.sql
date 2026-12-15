-- V0.8.0 Hotfix: Add explicit WHERE clause for pg_safeupdate compatibility in snapocr_admin_update_quota_config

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

    -- Explicit WHERE clause required by Supabase pg_safeupdate
    update public.snapocr_eval_invites
    set quota_per_month = public.snapocr_resolve_effective_quota(contributor_tier, custom_quota_override, quota_per_month)
    where user_id is not null;

    return public.snapocr_admin_get_quota_config();
end;
$$;

revoke all on function public.snapocr_admin_update_quota_config(text, integer, jsonb) from public, anon;
grant execute on function public.snapocr_admin_update_quota_config(text, integer, jsonb) to authenticated;
