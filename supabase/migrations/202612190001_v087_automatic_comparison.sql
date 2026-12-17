-- V0.8.7: the comparison worker can prepare and pin a synthetic benchmark.
begin;

alter table public.snapocr_comparison_config
  add column automatic_fixture boolean not null default false;

-- Existing private sets keep their approved bytes and identifiers.
update public.snapocr_comparison_config
set automatic_fixture = true
where manifest_sha = repeat('0', 64);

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
  v_automatic boolean;
  v_expires timestamptz;
begin
  perform public.snapocr_comparison_check_admin();
  if p_agent is null or p_agent not in ('text', 'photo') then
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

  perform 1 from public.snapocr_agent_heads where agent = p_agent for update;
  select * into v_existing from public.snapocr_comparison_config where agent = p_agent for update;
  v_has_existing := found;

  v_ceiling := round(p_ceiling_cny * 1000000)::bigint;
  v_total := round(p_total_cny * 1000000)::bigint;
  v_call := round(p_call_cny * 1000000)::bigint;

  v_sha := lower(btrim(coalesce(p_manifest_sha, '')));
  if v_sha <> '' and (v_sha = repeat('0', 64) or v_sha !~ '^[a-f0-9]{64}$') then
    raise exception '固定集 SHA-256 格式错误，须为 64 位十六进制字符';
  end if;
  v_automatic := v_sha = '' and (not v_has_existing or v_existing.automatic_fixture
                                  or v_existing.manifest_sha = repeat('0', 64));
  if v_sha = '' then
    v_sha := coalesce(v_existing.manifest_sha, repeat('0', 64));
  end if;
  if v_automatic and p_enabled and v_has_existing and not v_existing.enabled then
    v_sha := repeat('0', 64);
  end if;

  v_ref := btrim(coalesce(p_approval_ref, ''));
  if v_ref = '' then
    v_ref := case when v_has_existing and v_existing.approval_ref <> '' then v_existing.approval_ref
                  else 'admin-' || to_char(clock_timestamp() at time zone 'UTC', 'YYYYMMDD') end;
  end if;

  v_expires := clock_timestamp() + make_interval(days => p_valid_days);

  insert into public.snapocr_comparison_config(
    agent, enabled, manifest_sha, automatic_fixture, approval_ref, expires_at,
    ceiling_microcny, total_microcny, call_microcny, model, timeout_seconds
  )
  values (
    p_agent, p_enabled, v_sha, v_automatic, left(v_ref, 100), v_expires,
    v_ceiling, v_total, v_call, 'wan2.7-image-pro', p_timeout_seconds
  )
  on conflict (agent) do update set
    enabled = excluded.enabled,
    manifest_sha = excluded.manifest_sha,
    automatic_fixture = excluded.automatic_fixture,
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
      'automatic_fixture', v_automatic,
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
-- Cloud comparisons cover cloud scenes. They cannot admit on-device changes.
create or replace function public.snapocr_comparison_gate() returns trigger language plpgsql set search_path='' as $$
declare
 target text;
 baseline_policy jsonb;
 candidate_policy jsonb;
begin
 if new.trial is not null and new.trial is distinct from old.trial then
  target:=new.trial;
 elsif old.trial is not null and new.live=old.trial and new.live is distinct from old.live then
  target:=new.live;
 else return new;
 end if;
 select policy_json into baseline_policy from public.snapocr_agent_policies where version=old.live;
 select policy_json into candidate_policy from public.snapocr_agent_policies where version=target;
 if baseline_policy is null or candidate_policy is null
    or (baseline_policy->'ocr_params') is distinct from (candidate_policy->'ocr_params')
    or (baseline_policy->'doc_params') is distinct from (candidate_policy->'doc_params')
    or exists (
      select 1
      from jsonb_each(coalesce(baseline_policy->'scenes','{}'::jsonb)) as before_scene
      full join jsonb_each(coalesce(candidate_policy->'scenes','{}'::jsonb)) as after_scene using (key)
      where (before_scene.value->'local_params') is distinct from (after_scene.value->'local_params')
    ) then
   raise exception 'On-device comparison required for local policy changes';
 end if;
 perform 1 from public.snapocr_comparison_config where agent=old.agent for share;
 if not exists(
   select 1 from public.snapocr_comparisons b join public.snapocr_comparison_config cfg
    on cfg.agent=b.agent and cfg.manifest_sha=b.manifest_sha and cfg.approval_ref=b.approval_ref and cfg.model=b.model
   where b.agent=old.agent and b.baseline=old.live and b.candidate=target and b.status='approved'
    and least(b.expires_at,cfg.expires_at)>clock_timestamp()
    and b.expected=(select count(*) from public.snapocr_comparison_cases c
      join public.snapocr_comparison_images i using(batch,sample)
      where c.batch=b.id and c.status='complete' and not c.regression and c.protection_ok
       and c.new_score>=greatest(c.old_score,3) and c.reviewed_at is not null)
    and not exists(select 1 from public.snapocr_learning l where l.agent=b.agent
      and l.scene not in ('photo_local','ocr_post','doc_scan') and
      (select count(*) from public.snapocr_comparison_cases c where c.batch=b.id and c.scene=l.scene)<3)
 ) then raise exception 'Approved paired comparison required'; end if;
 return new;
end $$;

commit;
