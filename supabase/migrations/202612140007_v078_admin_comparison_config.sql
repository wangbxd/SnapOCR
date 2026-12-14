-- V0.7.8: Admin mobile UI management for paid comparison switch, CNY budget limits,
-- validity window, and fixed benchmark manifest hash (no SQL needed for routine ops).
begin;

create or replace function public.snapocr_admin_comparison_configs()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.snapocr_comparison_check_admin();
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'agent', a.agent,
      'configured', c.agent is not null,
      'enabled', coalesce(c.enabled, false),
      'manifest_sha', case when c.manifest_sha = repeat('0', 64) then '' else coalesce(c.manifest_sha, '') end,
      'approval_ref', coalesce(c.approval_ref, ''),
      'expires_at', c.expires_at,
      'ceiling_microcny', coalesce(c.ceiling_microcny, case when a.agent = 'photo' then 12000000 else 18000000 end),
      'total_microcny', coalesce(c.total_microcny, case when a.agent = 'photo' then 12000000 else 18000000 end),
      'call_microcny', coalesce(c.call_microcny, 500000),
      'model', coalesce(c.model, 'wan2.7-image-pro'),
      'timeout_seconds', coalesce(c.timeout_seconds, 300)
    ) order by a.agent)
    from (values ('photo'), ('text')) as a(agent)
    left join public.snapocr_comparison_config c on c.agent = a.agent
  ), '[]'::jsonb);
end;
$$;
revoke all on function public.snapocr_admin_comparison_configs() from public, anon;
grant execute on function public.snapocr_admin_comparison_configs() to authenticated;

create or replace function public.snapocr_admin_upsert_comparison_config(
  p_agent text,
  p_enabled boolean,
  p_ceiling_cny numeric,
  p_total_cny numeric,
  p_call_cny numeric default 0.50,
  p_valid_days int default 30,
  p_manifest_sha text default null,
  p_approval_ref text default null,
  p_timeout_seconds int default 300
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_existing public.snapocr_comparison_config%rowtype;
  v_has_existing boolean := false;
  v_ceiling bigint;
  v_total bigint;
  v_call bigint;
  v_sha text;
  v_ref text;
  v_expires timestamptz;
begin
  perform public.snapocr_comparison_check_admin();
  if p_agent not in ('text', 'photo') then
    raise exception 'Invalid agent';
  end if;
  if p_ceiling_cny is null or p_ceiling_cny <= 0 or p_total_cny is null or p_total_cny < p_ceiling_cny then
    raise exception '预算上限无效：累计总上限必须大于等于单批上限且大于 0';
  end if;
  if p_call_cny is null or p_call_cny <= 0 or p_call_cny > p_ceiling_cny then
    raise exception '单张预估费用无效';
  end if;
  if p_valid_days is null or p_valid_days not between 1 and 365 then
    raise exception '授权有效天数须在 1 至 365 天之间';
  end if;
  if p_timeout_seconds is null or p_timeout_seconds not between 10 and 600 then
    raise exception '超时时间须在 10 至 600 秒之间';
  end if;

  select * into v_existing from public.snapocr_comparison_config where agent = p_agent for update;
  v_has_existing := found;

  v_ceiling := round(p_ceiling_cny * 1000000)::bigint;
  v_total := round(p_total_cny * 1000000)::bigint;
  v_call := round(p_call_cny * 1000000)::bigint;

  v_sha := lower(btrim(coalesce(p_manifest_sha, '')));
  if v_sha = '' and v_has_existing then
    v_sha := v_existing.manifest_sha;
  end if;
  if p_enabled and (v_sha = '' or v_sha = repeat('0', 64) or v_sha !~ '^[a-f0-9]{64}$') then
    raise exception '开启实测前请填写有效的 64 位固定集 SHA-256 哈希';
  end if;
  if v_sha = '' then
    v_sha := repeat('0', 64);
  elsif v_sha !~ '^[a-f0-9]{64}$' then
    raise exception '固定集 SHA-256 格式错误，须为 64 位十六进制字符';
  end if;

  v_ref := btrim(coalesce(p_approval_ref, ''));
  if v_ref = '' then
    v_ref := case when v_has_existing and v_existing.approval_ref <> '' then v_existing.approval_ref
                  else 'admin-' || to_char(clock_timestamp() at time zone 'UTC', 'YYYYMMDD') end;
  end if;

  v_expires := clock_timestamp() + make_interval(days => p_valid_days);

  insert into public.snapocr_comparison_config(
    agent, enabled, manifest_sha, approval_ref, expires_at,
    ceiling_microcny, total_microcny, call_microcny, model, timeout_seconds
  )
  values (
    p_agent, p_enabled, v_sha, left(v_ref, 100), v_expires,
    v_ceiling, v_total, v_call, 'wan2.7-image-pro', p_timeout_seconds
  )
  on conflict (agent) do update set
    enabled = excluded.enabled,
    manifest_sha = excluded.manifest_sha,
    approval_ref = excluded.approval_ref,
    expires_at = excluded.expires_at,
    ceiling_microcny = excluded.ceiling_microcny,
    total_microcny = excluded.total_microcny,
    call_microcny = excluded.call_microcny,
    timeout_seconds = excluded.timeout_seconds;

  insert into public.snapocr_learning_audit(actor, subject, action, after_value)
  values (
    auth.uid(),
    p_agent,
    'comparison_config_update',
    jsonb_build_object(
      'enabled', p_enabled,
      'ceiling_cny', p_ceiling_cny,
      'total_cny', p_total_cny,
      'valid_days', p_valid_days
    )::text
  );

  return jsonb_build_object(
    'agent', p_agent,
    'enabled', p_enabled,
    'ceiling_microcny', v_ceiling,
    'total_microcny', v_total,
    'expires_at', v_expires
  );
end;
$$;
revoke all on function public.snapocr_admin_upsert_comparison_config(text, boolean, numeric, numeric, numeric, int, text, text, int) from public, anon;
grant execute on function public.snapocr_admin_upsert_comparison_config(text, boolean, numeric, numeric, numeric, int, text, text, int) to authenticated;

commit;
