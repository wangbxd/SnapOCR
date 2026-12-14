-- V0.7.6: Dual-Agent hybrid learning, core experience summaries,
-- typical failure bank, special & global review scheduling with strict dedup & rollback.
begin;

-- 1. Per-agent hybrid learning & review configuration and independent global progress counter.
create table public.snapocr_hybrid_config (
  agent text primary key references public.snapocr_agent_heads(agent),
  history_retrieval_enabled boolean not null default true,
  special_review_enabled boolean not null default true,
  global_review_enabled boolean not null default true,
  success_ref_limit int not null default 8 check (success_ref_limit between 0 and 10),
  failure_ref_limit int not null default 4 check (failure_ref_limit between 0 and 5),
  special_window_days int not null default 7 check (special_window_days between 1 and 90),
  special_repeat_threshold int not null default 3 check (special_repeat_threshold between 2 and 20),
  special_cooldown_hours int not null default 24 check (special_cooldown_hours between 1 and 168),
  global_sample_threshold int not null default 100 check (global_sample_threshold between 10 and 500),
  learned_since_global int not null default 0 check (learned_since_global >= 0),
  total_learned_samples int not null default 0 check (total_learned_samples >= 0),
  last_global_review_at timestamptz,
  revision uuid not null default gen_random_uuid(),
  updated_at timestamptz not null default now()
);

insert into public.snapocr_hybrid_config(agent)
values ('text'), ('photo')
on conflict (agent) do nothing;

-- 2. Unique credited new samples table (retrieval, retries, and eval never double-count).
create table public.snapocr_credited_samples (
  sample_id uuid primary key references public.snapocr_eval_samples(id) on delete cascade,
  agent text not null references public.snapocr_agent_heads(agent),
  credited_at timestamptz not null default now()
);

-- 3. Core experience summaries per agent (supports cold start when absent, invalidated on withdrawal).
create table public.snapocr_core_summaries (
  id uuid primary key default gen_random_uuid(),
  agent text not null references public.snapocr_agent_heads(agent),
  version int not null check (version >= 1),
  status text not null default 'active' check (status in ('active', 'invalidated', 'rolled_back')),
  baseline_policy text not null,
  summary_text text not null check (length(btrim(summary_text)) between 1 and 1200),
  protection_rules jsonb not null default '[]'::jsonb,
  source_sample_ids uuid[] not null default '{}',
  needs_regeneration boolean not null default false,
  created_at timestamptz not null default now(),
  unique (agent, version)
);

-- 4. Typical failure memories (explainable failures only; excludes new_request, retry, undo, uncertain).
create table public.snapocr_failure_memories (
  id uuid primary key default gen_random_uuid(),
  sample_id uuid not null unique references public.snapocr_eval_samples(id) on delete cascade,
  owner_user_id uuid not null references auth.users(id) on delete cascade,
  agent text not null references public.snapocr_agent_heads(agent),
  scene text not null references public.snapocr_learning(scene),
  session_key text not null default '',
  failure_type text not null check (failure_type in ('mis_edit', 'ghosting', 'omission', 'wrong_text', 'style_mismatch')),
  attribution text not null check (attribution = 'correction'),
  status text not null default 'active' check (status in ('active', 'disabled', 'withdrawn')),
  title text not null check (length(btrim(title)) between 1 and 80),
  failure_summary text not null check (length(btrim(failure_summary)) between 1 and 240),
  guard_rule text not null check (length(btrim(guard_rule)) between 1 and 200),
  created_at timestamptz not null default now(),
  check (failure_summary !~* '(https?://|sk-[A-Za-z0-9_-]{8,})'),
  check (guard_rule !~* '(https?://|sk-[A-Za-z0-9_-]{8,})')
);

create index snapocr_failure_memories_window_idx
  on public.snapocr_failure_memories(agent, scene, failure_type, created_at desc)
  where status = 'active';

-- 5. Hybrid incremental, special, and global review runs with dedup & frozen config snapshots.
create table public.snapocr_review_runs (
  id uuid primary key default gen_random_uuid(),
  agent text not null references public.snapocr_agent_heads(agent),
  mode text not null check (mode in ('incremental', 'special', 'global')),
  trigger_reasons text[] not null default '{}',
  target_scenes text[] not null default '{}',
  baseline_version text not null,
  candidate_version text,
  dedup_key text not null unique,
  status text not null default 'queued' check (status in ('queued', 'running', 'completed', 'failed', 'blocked', 'cancelled')),
  new_sample_count int not null default 0 check (new_sample_count >= 0),
  success_ref_count int not null default 0 check (success_ref_count >= 0),
  failure_ref_count int not null default 0 check (failure_ref_count >= 0),
  range_end_learned int not null default 0 check (range_end_learned >= 0),
  summary_version int,
  estimated_microcny bigint not null default 0 check (estimated_microcny >= 0),
  block_reason text not null default '',
  config_snapshot jsonb not null default '{}'::jsonb,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  finished_at timestamptz
);

create index snapocr_review_runs_agent_idx
  on public.snapocr_review_runs(agent, created_at desc);

alter table public.snapocr_hybrid_config enable row level security;
alter table public.snapocr_credited_samples enable row level security;
alter table public.snapocr_core_summaries enable row level security;
alter table public.snapocr_failure_memories enable row level security;
alter table public.snapocr_review_runs enable row level security;

revoke all on public.snapocr_hybrid_config,
  public.snapocr_credited_samples,
  public.snapocr_core_summaries,
  public.snapocr_failure_memories,
  public.snapocr_review_runs
  from public, anon, authenticated;

-- 6. Trigger: when a sample is withdrawn, deleted, or reuse revoked, clean failure memory & invalidate summaries.
create or replace function public.snapocr_cleanup_hybrid_on_sample_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_agent text;
  v_removed int := 0;
  v_invalidated int := 0;
  v_epoch bigint;
begin
  if tg_op = 'UPDATE' and not (
    (new.status = 'withdrawn' and old.status is distinct from 'withdrawn')
    or (new.allow_memory_reuse = false and old.allow_memory_reuse = true)
  ) then
    return null;
  end if;

  v_agent := case when old.scene_tag like 'photo%' then 'photo' else 'text' end;

  delete from public.snapocr_failure_memories where sample_id = old.id;
  get diagnostics v_removed = row_count;

  update public.snapocr_core_summaries
  set status = 'invalidated',
      needs_regeneration = true
  where agent = v_agent
    and status = 'active'
    and old.id = any(source_sample_ids);
  get diagnostics v_invalidated = row_count;

  if v_removed > 0 or v_invalidated > 0 then
    v_epoch := public.snapocr_bump_memory_epoch(v_agent);
    insert into public.snapocr_memory_cleanup_log(sample_id, owner_user_id, agent, reason, removed_memory_count, new_cache_epoch)
    values (
      old.id,
      old.user_id,
      v_agent,
      case when tg_op = 'DELETE' then 'sample_deleted'
           when new.status = 'withdrawn' then 'sample_withdrawn'
           else 'reuse_revoked' end,
      v_removed + v_invalidated,
      v_epoch
    );
  end if;

  return null;
end;
$$;
revoke all on function public.snapocr_cleanup_hybrid_on_sample_change() from public, anon, authenticated;

create trigger snapocr_eval_samples_hybrid_cleanup
  after delete or update of status, allow_memory_reuse
  on public.snapocr_eval_samples
  for each row execute function public.snapocr_cleanup_hybrid_on_sample_change();

-- 7. Credit unique newly-learned samples per agent and auto-queue global review at threshold.
create or replace function public.snapocr_credit_learned_samples(
  p_agent text,
  p_sample_ids uuid[]
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_cfg public.snapocr_hybrid_config%rowtype;
  v_head public.snapocr_agent_heads%rowtype;
  v_added int := 0;
  v_run_id uuid;
  v_dedup text;
begin
  if p_agent not in ('text', 'photo') then
    raise exception 'Invalid agent';
  end if;

  select * into strict v_cfg from public.snapocr_hybrid_config where agent = p_agent for update;
  select * into strict v_head from public.snapocr_agent_heads where agent = p_agent;

  insert into public.snapocr_credited_samples(sample_id, agent)
  select distinct s.id, p_agent
  from public.snapocr_eval_samples s
  where s.id = any(coalesce(p_sample_ids, '{}'))
    and s.status <> 'withdrawn'
    and ((p_agent = 'photo' and s.scene_tag like 'photo%') or (p_agent = 'text' and s.scene_tag not like 'photo%'))
  on conflict (sample_id) do nothing;
  get diagnostics v_added = row_count;

  if v_added > 0 then
    update public.snapocr_hybrid_config
    set learned_since_global = learned_since_global + v_added,
        total_learned_samples = total_learned_samples + v_added,
        updated_at = clock_timestamp()
    where agent = p_agent
    returning * into v_cfg;
  end if;

  if v_cfg.global_review_enabled and v_cfg.learned_since_global >= v_cfg.global_sample_threshold then
    select id into v_run_id
    from public.snapocr_review_runs
    where agent = p_agent and mode = 'global' and status in ('queued', 'running')
    limit 1;

    if v_run_id is null then
      v_dedup := p_agent || ':global:' || v_head.live || ':' || v_cfg.total_learned_samples::text;
      insert into public.snapocr_review_runs(
        agent, mode, trigger_reasons, target_scenes, baseline_version, dedup_key,
        status, new_sample_count, range_end_learned, config_snapshot
      )
      values (
        p_agent, 'global', array['global_threshold_reached'],
        (select array_agg(scene order by scene) from public.snapocr_learning where agent = p_agent),
        v_head.live, v_dedup, 'queued',
        v_cfg.learned_since_global, v_cfg.learned_since_global,
        to_jsonb(v_cfg)
      )
      on conflict (dedup_key) do nothing
      returning id into v_run_id;
    end if;
  end if;

  return jsonb_build_object(
    'agent', p_agent,
    'credited', v_added,
    'learned_since_global', v_cfg.learned_since_global,
    'total_learned_samples', v_cfg.total_learned_samples,
    'global_run_id', v_run_id
  );
end;
$$;
revoke all on function public.snapocr_credit_learned_samples(text, uuid[]) from public, anon, authenticated;

-- 8. Finish a review run: global completion advances only by range_end_learned (preserving mid-run additions);
-- failures never reset learned_since_global.
create or replace function public.snapocr_finish_review_run(
  p_run_id uuid,
  p_status text,
  p_candidate text default null,
  p_block_reason text default ''
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_run public.snapocr_review_runs%rowtype;
begin
  if p_status not in ('completed', 'failed', 'blocked', 'cancelled') then
    raise exception 'Invalid finish status';
  end if;
  select * into strict v_run from public.snapocr_review_runs where id = p_run_id for update;
  if v_run.status in ('completed', 'failed', 'blocked', 'cancelled') then
    return;
  end if;

  update public.snapocr_review_runs
  set status = p_status,
      candidate_version = coalesce(p_candidate, candidate_version),
      block_reason = coalesce(p_block_reason, ''),
      finished_at = clock_timestamp()
  where id = p_run_id;

  if v_run.mode = 'global' and p_status = 'completed' then
    update public.snapocr_hybrid_config
    set learned_since_global = greatest(0, learned_since_global - v_run.range_end_learned),
        last_global_review_at = clock_timestamp(),
        updated_at = clock_timestamp()
    where agent = v_run.agent;
  end if;
end;
$$;
revoke all on function public.snapocr_finish_review_run(uuid, text, text, text) from public, anon, authenticated;

-- 9. Special review check: deduplicates repeated retries within the same session_key and respects cooldown.
create or replace function public.snapocr_check_special_review(
  p_agent text,
  p_scene text,
  p_failure_type text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_cfg public.snapocr_hybrid_config%rowtype;
  v_head public.snapocr_agent_heads%rowtype;
  v_distinct_cases int;
  v_recent_run uuid;
  v_run_id uuid;
  v_dedup text;
begin
  select * into strict v_cfg from public.snapocr_hybrid_config where agent = p_agent;
  if not v_cfg.special_review_enabled then
    return null;
  end if;

  select count(distinct case when session_key <> '' then session_key else sample_id::text end)
  into v_distinct_cases
  from public.snapocr_failure_memories
  where agent = p_agent
    and scene = p_scene
    and failure_type = p_failure_type
    and status = 'active'
    and created_at >= clock_timestamp() - make_interval(days => v_cfg.special_window_days);

  if v_distinct_cases < v_cfg.special_repeat_threshold then
    return null;
  end if;

  select id into v_recent_run
  from public.snapocr_review_runs
  where agent = p_agent
    and mode = 'special'
    and p_scene = any(target_scenes)
    and (
      status in ('queued', 'running')
      or created_at >= clock_timestamp() - make_interval(hours => v_cfg.special_cooldown_hours)
    )
  limit 1;

  if v_recent_run is not null then
    return v_recent_run;
  end if;

  select * into strict v_head from public.snapocr_agent_heads where agent = p_agent;
  v_dedup := p_agent || ':special:' || p_scene || ':' || p_failure_type || ':' || v_head.live || ':' || to_char(clock_timestamp() at time zone 'UTC', 'YYYYMMDDHH24');

  insert into public.snapocr_review_runs(
    agent, mode, trigger_reasons, target_scenes, baseline_version, dedup_key,
    status, failure_ref_count, config_snapshot
  )
  values (
    p_agent, 'special', array['repeat_failure:' || p_failure_type], array[p_scene],
    v_head.live, v_dedup, 'queued', v_distinct_cases, to_jsonb(v_cfg)
  )
  on conflict (dedup_key) do nothing
  returning id into v_run_id;

  return v_run_id;
end;
$$;
revoke all on function public.snapocr_check_special_review(text, text, text) from public, anon, authenticated;

-- 10. Admin Hybrid Learning Overview & Action RPCs.
create or replace function public.snapocr_admin_hybrid_overview()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.snapocr_comparison_check_admin();
  return jsonb_build_object(
    'configs', coalesce((
      select jsonb_agg(jsonb_build_object(
        'agent', c.agent,
        'history_retrieval_enabled', c.history_retrieval_enabled,
        'special_review_enabled', c.special_review_enabled,
        'global_review_enabled', c.global_review_enabled,
        'success_ref_limit', c.success_ref_limit,
        'failure_ref_limit', c.failure_ref_limit,
        'special_window_days', c.special_window_days,
        'special_repeat_threshold', c.special_repeat_threshold,
        'special_cooldown_hours', c.special_cooldown_hours,
        'global_sample_threshold', c.global_sample_threshold,
        'learned_since_global', c.learned_since_global,
        'total_learned_samples', c.total_learned_samples,
        'last_global_review_at', c.last_global_review_at,
        'revision', c.revision,
        'active_failure_count', (select count(*) from public.snapocr_failure_memories f where f.agent = c.agent and f.status = 'active'),
        'summary_version', (select s.version from public.snapocr_core_summaries s where s.agent = c.agent and s.status = 'active' order by s.version desc limit 1),
        'summary_needs_regen', coalesce((select bool_or(s.needs_regeneration) from public.snapocr_core_summaries s where s.agent = c.agent and s.status in ('active','invalidated')), false)
      ) order by c.agent)
      from public.snapocr_hybrid_config c
    ), '[]'::jsonb),
    'runs', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', r.id,
        'agent', r.agent,
        'mode', r.mode,
        'trigger_reasons', r.trigger_reasons,
        'target_scenes', r.target_scenes,
        'baseline_version', r.baseline_version,
        'candidate_version', r.candidate_version,
        'status', r.status,
        'new_sample_count', r.new_sample_count,
        'success_ref_count', r.success_ref_count,
        'failure_ref_count', r.failure_ref_count,
        'range_end_learned', r.range_end_learned,
        'estimated_microcny', r.estimated_microcny,
        'block_reason', r.block_reason,
        'created_at', r.created_at,
        'finished_at', r.finished_at
      ) order by r.created_at desc)
      from (
        select * from public.snapocr_review_runs
        order by created_at desc limit 24
      ) r
    ), '[]'::jsonb)
  );
end;
$$;
revoke all on function public.snapocr_admin_hybrid_overview() from public, anon;
grant execute on function public.snapocr_admin_hybrid_overview() to authenticated;

create or replace function public.snapocr_admin_hybrid_action(
  p_action text,
  p_agent text,
  p_revision uuid,
  p_payload jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_cfg public.snapocr_hybrid_config%rowtype;
  v_head public.snapocr_agent_heads%rowtype;
  v_existing uuid;
  v_run_id uuid;
  v_scenes text[];
  v_est_microcny bigint;
  v_dedup text;
begin
  perform public.snapocr_comparison_check_admin();
  if p_agent not in ('text', 'photo') then
    raise exception 'Invalid agent';
  end if;

  select * into strict v_cfg from public.snapocr_hybrid_config where agent = p_agent for update;
  if v_cfg.revision <> p_revision then
    raise exception 'Refresh required' using errcode = '40001';
  end if;

  select array_agg(scene order by scene) into v_scenes
  from public.snapocr_learning where agent = p_agent;

  if p_action = 'preview_manual_global' then
    -- Estimate: 1 grouping summary + 1 merge call (~0.20 CNY) + optional fixed comparison preview.
    v_est_microcny := greatest(1, coalesce(array_length(v_scenes, 1), 1)) * 50000;
    return jsonb_build_object(
      'agent', p_agent,
      'scenes', coalesce(to_jsonb(v_scenes), '[]'::jsonb),
      'learned_since_global', v_cfg.learned_since_global,
      'global_sample_threshold', v_cfg.global_sample_threshold,
      'estimated_microcny', v_est_microcny
    );

  elsif p_action = 'update_config' then
    update public.snapocr_hybrid_config
    set history_retrieval_enabled = coalesce((p_payload->>'history_retrieval_enabled')::boolean, history_retrieval_enabled),
        special_review_enabled = coalesce((p_payload->>'special_review_enabled')::boolean, special_review_enabled),
        global_review_enabled = coalesce((p_payload->>'global_review_enabled')::boolean, global_review_enabled),
        global_sample_threshold = coalesce((p_payload->>'global_sample_threshold')::int, global_sample_threshold),
        special_repeat_threshold = coalesce((p_payload->>'special_repeat_threshold')::int, special_repeat_threshold),
        special_window_days = coalesce((p_payload->>'special_window_days')::int, special_window_days),
        special_cooldown_hours = coalesce((p_payload->>'special_cooldown_hours')::int, special_cooldown_hours),
        revision = gen_random_uuid(),
        updated_at = clock_timestamp()
    where agent = p_agent
    returning * into v_cfg;

    insert into public.snapocr_learning_audit(actor, subject, action, after_value)
    values (auth.uid(), p_agent, 'hybrid_config_update', coalesce(p_payload::text, '{}'));
    return jsonb_build_object('revision', v_cfg.revision);

  elsif p_action = 'trigger_manual_global' then
    if not v_cfg.global_review_enabled then
      raise exception 'Global review is disabled for this agent';
    end if;
    select id into v_existing
    from public.snapocr_review_runs
    where agent = p_agent and mode = 'global' and status in ('queued', 'running')
    limit 1;

    if v_existing is not null then
      update public.snapocr_review_runs
      set trigger_reasons = case
        when 'manual_global' = any(trigger_reasons) then trigger_reasons
        else array_append(trigger_reasons, 'manual_global')
      end
      where id = v_existing;
      return jsonb_build_object('run_id', v_existing, 'merged', true);
    end if;

    select * into strict v_head from public.snapocr_agent_heads where agent = p_agent;
    v_est_microcny := greatest(1, coalesce(array_length(v_scenes, 1), 1)) * 50000;
    v_dedup := p_agent || ':global:manual:' || v_head.live || ':' || v_cfg.total_learned_samples::text;

    insert into public.snapocr_review_runs(
      agent, mode, trigger_reasons, target_scenes, baseline_version, dedup_key,
      status, new_sample_count, range_end_learned, estimated_microcny,
      config_snapshot, created_by
    )
    values (
      p_agent, 'global', array['manual_global'], coalesce(v_scenes, '{}'),
      v_head.live, v_dedup, 'queued',
      v_cfg.learned_since_global, v_cfg.learned_since_global, v_est_microcny,
      to_jsonb(v_cfg), auth.uid()
    )
    on conflict (dedup_key) do update
      set trigger_reasons = case
        when 'manual_global' = any(public.snapocr_review_runs.trigger_reasons) then public.snapocr_review_runs.trigger_reasons
        else array_append(public.snapocr_review_runs.trigger_reasons, 'manual_global')
      end
    returning id into v_run_id;

    insert into public.snapocr_learning_audit(actor, subject, action, after_value)
    values (auth.uid(), p_agent, 'manual_global_review', coalesce(v_run_id::text, ''));
    return jsonb_build_object('run_id', v_run_id, 'merged', false);

  elsif p_action = 'rollback_summary' then
    update public.snapocr_core_summaries
    set status = 'rolled_back'
    where agent = p_agent and status = 'active';
    insert into public.snapocr_learning_audit(actor, subject, action, after_value)
    values (auth.uid(), p_agent, 'rollback_summary', 'rolled_back');
    return jsonb_build_object('rolled_back', true);

  else
    raise exception 'Unsupported hybrid action';
  end if;
end;
$$;
revoke all on function public.snapocr_admin_hybrid_action(text, text, uuid, jsonb) from public, anon;
grant execute on function public.snapocr_admin_hybrid_action(text, text, uuid, jsonb) to authenticated;

commit;
