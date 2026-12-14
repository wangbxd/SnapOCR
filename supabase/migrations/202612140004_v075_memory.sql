-- V0.7.5: Multi-turn error attribution, sanitized success case memory bank,
-- retrieval with strict privacy isolation, withdrawal/deletion cleanup & kill-switch.
begin;

-- 1. Opt-in memory reuse flag on evaluation samples (legacy samples stay false).
alter table public.snapocr_eval_samples
  add column if not exists allow_memory_reuse boolean not null default false;

-- 2. Per-agent memory retrieval config & monotonic cache_epoch for client invalidation.
create table public.snapocr_memory_config (
  agent text primary key references public.snapocr_agent_heads(agent),
  enabled boolean not null default true,
  max_results int not null default 3 check (max_results between 1 and 5),
  cache_epoch bigint not null default 1 check (cache_epoch >= 1),
  updated_at timestamptz not null default now()
);

insert into public.snapocr_memory_config(agent)
values ('text'), ('photo')
on conflict (agent) do nothing;

-- 3. Multi-turn attribution records (uncertain items require human review).
create table public.snapocr_turn_attributions (
  id uuid primary key default gen_random_uuid(),
  sample_id uuid not null unique references public.snapocr_eval_samples(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  agent text not null references public.snapocr_agent_heads(agent),
  scene text not null references public.snapocr_learning(scene),
  attribution text not null check (attribution in ('correction', 'retry', 'undo', 'new_request', 'uncertain')),
  confidence numeric(4,3) not null default 0.500 check (confidence between 0 and 1),
  turn_count int not null default 1 check (turn_count between 1 and 24),
  summary text not null default '' check (length(summary) <= 300),
  needs_review boolean not null default false,
  reviewed_by uuid references auth.users(id) on delete set null,
  reviewed_at timestamptz,
  created_at timestamptz not null default now()
);

create index snapocr_turn_attributions_review_idx
  on public.snapocr_turn_attributions(needs_review, created_at desc)
  where needs_review = true;

-- 4. Sanitized reusable success case memory bank (no raw images, no raw sessions, no PII).
create table public.snapocr_case_memories (
  id uuid primary key default gen_random_uuid(),
  sample_id uuid not null unique references public.snapocr_eval_samples(id) on delete cascade,
  owner_user_id uuid not null references auth.users(id) on delete cascade,
  agent text not null references public.snapocr_agent_heads(agent),
  scene text not null references public.snapocr_learning(scene),
  attribution text not null check (attribution in ('correction', 'retry', 'new_request')),
  scope text not null default 'shared_sanitized' check (scope in ('shared_sanitized', 'self_only')),
  status text not null default 'pending_review' check (status in ('pending_review', 'active', 'disabled', 'withdrawn')),
  title text not null check (length(btrim(title)) between 1 and 80),
  trigger_keywords text[] not null default '{}',
  lesson text not null check (length(btrim(lesson)) between 1 and 260),
  avoid_pitfall text not null default '' check (length(avoid_pitfall) <= 180),
  hit_count int not null default 0 check (hit_count >= 0),
  approved_by uuid references auth.users(id) on delete set null,
  approved_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (lesson !~* '(https?://|sk-[A-Za-z0-9_-]{8,})'),
  check (avoid_pitfall !~* '(https?://|sk-[A-Za-z0-9_-]{8,})')
);

create index snapocr_case_memories_lookup_idx
  on public.snapocr_case_memories(agent, scene, status, scope);

-- 5. Cleanup audit log for withdrawal, revocation, deletion and account erasure.
create table public.snapocr_memory_cleanup_log (
  id uuid primary key default gen_random_uuid(),
  sample_id uuid,
  owner_user_id uuid,
  agent text,
  reason text not null check (reason in ('sample_withdrawn', 'sample_deleted', 'account_deleted', 'admin_disabled', 'reuse_revoked')),
  removed_memory_count int not null default 0,
  new_cache_epoch bigint not null,
  cleaned_at timestamptz not null default now()
);

alter table public.snapocr_memory_config enable row level security;
alter table public.snapocr_turn_attributions enable row level security;
alter table public.snapocr_case_memories enable row level security;
alter table public.snapocr_memory_cleanup_log enable row level security;

revoke all on public.snapocr_memory_config,
  public.snapocr_turn_attributions,
  public.snapocr_case_memories,
  public.snapocr_memory_cleanup_log
  from public, anon, authenticated;

-- Helper: bump cache_epoch for an agent (or both if null) and return max epoch.
create or replace function public.snapocr_bump_memory_epoch(p_agent text default null)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_epoch bigint;
begin
  update public.snapocr_memory_config
  set cache_epoch = cache_epoch + 1,
      updated_at = clock_timestamp()
  where p_agent is null or agent = p_agent;

  select coalesce(max(cache_epoch), 1) into v_epoch
  from public.snapocr_memory_config
  where p_agent is null or agent = p_agent;

  return v_epoch;
end;
$$;
revoke all on function public.snapocr_bump_memory_epoch(text) from public, anon, authenticated;

-- 6. Automatic cleanup trigger when a sample is withdrawn, deleted, or reuse is revoked.
create or replace function public.snapocr_cleanup_sample_memory()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_reason text;
  v_agent text;
  v_removed int := 0;
  v_epoch bigint;
begin
  if tg_op = 'DELETE' then
    v_reason := 'sample_deleted';
  elsif new.status = 'withdrawn' and old.status is distinct from 'withdrawn' then
    v_reason := 'sample_withdrawn';
  elsif new.allow_memory_reuse = false and old.allow_memory_reuse = true then
    v_reason := 'reuse_revoked';
  else
    return null;
  end if;

  v_agent := case when old.scene_tag like 'photo%' then 'photo' else 'text' end;

  delete from public.snapocr_case_memories
  where sample_id = old.id;
  get diagnostics v_removed = row_count;

  if v_reason in ('sample_withdrawn', 'sample_deleted') then
    delete from public.snapocr_turn_attributions where sample_id = old.id;
  end if;

  if v_removed > 0 or old.allow_memory_reuse = true then
    v_epoch := public.snapocr_bump_memory_epoch(v_agent);
    insert into public.snapocr_memory_cleanup_log(sample_id, owner_user_id, agent, reason, removed_memory_count, new_cache_epoch)
    values (old.id, old.user_id, v_agent, v_reason, v_removed, v_epoch);
  end if;

  return null;
end;
$$;
revoke all on function public.snapocr_cleanup_sample_memory() from public, anon, authenticated;

create trigger snapocr_eval_samples_memory_cleanup
  after delete or update of status, allow_memory_reuse
  on public.snapocr_eval_samples
  for each row execute function public.snapocr_cleanup_sample_memory();

-- Cascade cleanup when a user account is deleted directly from auth.users.
create or replace function public.snapocr_cleanup_deleted_memory_row()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_epoch bigint;
begin
  if not exists (select 1 from auth.users u where u.id = old.owner_user_id) then
    v_epoch := public.snapocr_bump_memory_epoch(old.agent);
    insert into public.snapocr_memory_cleanup_log(sample_id, owner_user_id, agent, reason, removed_memory_count, new_cache_epoch)
    values (old.sample_id, old.owner_user_id, old.agent, 'account_deleted', 1, v_epoch);
  end if;
  return null;
end;
$$;
revoke all on function public.snapocr_cleanup_deleted_memory_row() from public, anon, authenticated;

create trigger snapocr_case_memories_account_cleanup
  after delete on public.snapocr_case_memories
  for each row execute function public.snapocr_cleanup_deleted_memory_row();

-- 7. User RPC: revoke memory reuse authorization on own sample without withdrawing sample.
create or replace function public.snapocr_user_revoke_memory(p_sample_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  update public.snapocr_eval_samples
  set allow_memory_reuse = false
  where id = p_sample_id and user_id = auth.uid();
  if not found then
    raise exception 'Sample not found or unauthorized' using errcode = '42501';
  end if;
end;
$$;
revoke all on function public.snapocr_user_revoke_memory(uuid) from public, anon;
grant execute on function public.snapocr_user_revoke_memory(uuid) to authenticated;

-- 8. Client Retrieval RPC: returns ONLY sanitized approved lessons, never PII/images/other users' self_only rows.
create or replace function public.snapocr_retrieve_memories(
  p_agent text,
  p_scene text,
  p_query text default '',
  p_limit int default 3
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_cfg public.snapocr_memory_config%rowtype;
  v_uid uuid := auth.uid();
  v_lim int;
  v_q text := lower(coalesce(btrim(p_query), ''));
  v_items jsonb;
  v_ids uuid[];
begin
  if p_agent not in ('text', 'photo') then
    return jsonb_build_object('enabled', false, 'cache_epoch', 1, 'items', '[]'::jsonb);
  end if;

  select * into v_cfg from public.snapocr_memory_config where agent = p_agent;
  if not found or not v_cfg.enabled then
    return jsonb_build_object(
      'enabled', false,
      'cache_epoch', coalesce(v_cfg.cache_epoch, 1),
      'items', '[]'::jsonb
    );
  end if;

  v_lim := greatest(1, least(coalesce(p_limit, v_cfg.max_results), v_cfg.max_results));

  with ranked as (
    select
      m.id,
      m.scene,
      m.title,
      m.lesson,
      m.avoid_pitfall,
      (
        1.0
        + coalesce((
            select count(*)::numeric * 2.0
            from unnest(m.trigger_keywords) kw
            where v_q <> '' and length(kw) >= 2 and strpos(v_q, lower(kw)) > 0
          ), 0)
        + case when v_q <> '' and strpos(lower(m.title || ' ' || m.lesson), left(v_q, 12)) > 0 then 1.0 else 0.0 end
        + case when m.attribution = 'correction' then 0.5 else 0.0 end
      ) as score,
      m.approved_at
    from public.snapocr_case_memories m
    join public.snapocr_eval_samples s on s.id = m.sample_id
    where m.agent = p_agent
      and m.scene = p_scene
      and m.status = 'active'
      and s.status <> 'withdrawn'
      and s.allow_memory_reuse = true
      and (
        m.scope = 'shared_sanitized'
        or (m.scope = 'self_only' and v_uid is not null and m.owner_user_id = v_uid)
      )
    order by score desc, m.approved_at desc nulls last, m.created_at desc
    limit v_lim
  )
  select
    coalesce(jsonb_agg(jsonb_build_object(
      'id', id,
      'scene', scene,
      'title', title,
      'lesson', lesson,
      'avoid_pitfall', avoid_pitfall,
      'score', round(score, 2)
    ) order by score desc), '[]'::jsonb),
    coalesce(array_agg(id), '{}')
  into v_items, v_ids
  from ranked;

  if array_length(v_ids, 1) is not null then
    update public.snapocr_case_memories
    set hit_count = hit_count + 1
    where id = any(v_ids);
  end if;

  return jsonb_build_object(
    'enabled', true,
    'cache_epoch', v_cfg.cache_epoch,
    'items', v_items
  );
end;
$$;
revoke all on function public.snapocr_retrieve_memories(text, text, text, int) from public;
grant execute on function public.snapocr_retrieve_memories(text, text, text, int) to anon, authenticated;

-- 9. Admin Memory Overview & Actions RPCs.
create or replace function public.snapocr_admin_memory_overview()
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
        'enabled', c.enabled,
        'max_results', c.max_results,
        'cache_epoch', c.cache_epoch,
        'active_count', (select count(*) from public.snapocr_case_memories m where m.agent = c.agent and m.status = 'active'),
        'pending_count', (select count(*) from public.snapocr_case_memories m where m.agent = c.agent and m.status = 'pending_review'),
        'uncertain_count', (select count(*) from public.snapocr_turn_attributions a where a.agent = c.agent and a.needs_review = true)
      ) order by c.agent)
      from public.snapocr_memory_config c
    ), '[]'::jsonb),
    'uncertain_attributions', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', a.id,
        'sample_id', a.sample_id,
        'agent', a.agent,
        'scene', a.scene,
        'attribution', a.attribution,
        'confidence', a.confidence,
        'turn_count', a.turn_count,
        'summary', a.summary,
        'created_at', a.created_at
      ) order by a.created_at desc)
      from (
        select * from public.snapocr_turn_attributions
        where needs_review = true
        order by created_at desc limit 30
      ) a
    ), '[]'::jsonb),
    'memories', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', m.id,
        'agent', m.agent,
        'scene', m.scene,
        'attribution', m.attribution,
        'scope', m.scope,
        'status', m.status,
        'title', m.title,
        'lesson', m.lesson,
        'avoid_pitfall', m.avoid_pitfall,
        'hit_count', m.hit_count,
        'created_at', m.created_at
      ) order by case m.status when 'pending_review' then 0 when 'active' then 1 else 2 end, m.created_at desc)
      from (
        select * from public.snapocr_case_memories
        order by created_at desc limit 40
      ) m
    ), '[]'::jsonb),
    'recent_cleanups', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', l.id,
        'agent', l.agent,
        'reason', l.reason,
        'removed_memory_count', l.removed_memory_count,
        'new_cache_epoch', l.new_cache_epoch,
        'cleaned_at', l.cleaned_at
      ) order by l.cleaned_at desc)
      from (
        select * from public.snapocr_memory_cleanup_log
        order by cleaned_at desc limit 20
      ) l
    ), '[]'::jsonb)
  );
end;
$$;
revoke all on function public.snapocr_admin_memory_overview() from public, anon;
grant execute on function public.snapocr_admin_memory_overview() to authenticated;

create or replace function public.snapocr_admin_memory_action(
  p_action text,
  p_target text,
  p_value text default ''
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_mem public.snapocr_case_memories%rowtype;
  v_epoch bigint;
begin
  perform public.snapocr_comparison_check_admin();

  if p_action = 'toggle_agent' then
    if p_target not in ('text', 'photo') or p_value not in ('true', 'false') then
      raise exception 'Invalid memory toggle parameters';
    end if;
    update public.snapocr_memory_config
    set enabled = (p_value = 'true'),
        cache_epoch = cache_epoch + 1,
        updated_at = clock_timestamp()
    where agent = p_target;
    insert into public.snapocr_learning_audit(actor, subject, action, after_value)
    values (auth.uid(), p_target, 'memory_toggle', p_value);

  elsif p_action = 'resolve_attribution' then
    if p_value not in ('correction', 'retry', 'undo', 'new_request') then
      raise exception 'Invalid attribution label';
    end if;
    update public.snapocr_turn_attributions
    set attribution = p_value,
        needs_review = false,
        reviewed_by = auth.uid(),
        reviewed_at = clock_timestamp()
    where id = p_target::uuid;
    if not found then
      raise exception 'Attribution record not found';
    end if;
    insert into public.snapocr_learning_audit(actor, subject, action, after_value)
    values (auth.uid(), p_target, 'attribution_resolve', p_value);

  elsif p_action in ('approve_memory', 'disable_memory', 'delete_memory') then
    select * into strict v_mem from public.snapocr_case_memories where id = p_target::uuid for update;
    if p_action = 'approve_memory' then
      update public.snapocr_case_memories
      set status = 'active',
          approved_by = auth.uid(),
          approved_at = clock_timestamp(),
          updated_at = clock_timestamp()
      where id = v_mem.id;
    elsif p_action = 'disable_memory' then
      update public.snapocr_case_memories
      set status = 'disabled',
          updated_at = clock_timestamp()
      where id = v_mem.id;
      v_epoch := public.snapocr_bump_memory_epoch(v_mem.agent);
      insert into public.snapocr_memory_cleanup_log(sample_id, owner_user_id, agent, reason, removed_memory_count, new_cache_epoch)
      values (v_mem.sample_id, v_mem.owner_user_id, v_mem.agent, 'admin_disabled', 1, v_epoch);
    else
      delete from public.snapocr_case_memories where id = v_mem.id;
      v_epoch := public.snapocr_bump_memory_epoch(v_mem.agent);
      insert into public.snapocr_memory_cleanup_log(sample_id, owner_user_id, agent, reason, removed_memory_count, new_cache_epoch)
      values (v_mem.sample_id, v_mem.owner_user_id, v_mem.agent, 'admin_disabled', 1, v_epoch);
    end if;
    insert into public.snapocr_learning_audit(actor, subject, action, after_value)
    values (auth.uid(), v_mem.agent, p_action, v_mem.id::text);

  else
    raise exception 'Unsupported memory action';
  end if;
end;
$$;
revoke all on function public.snapocr_admin_memory_action(text, text, text) from public, anon;
grant execute on function public.snapocr_admin_memory_action(text, text, text) to authenticated;

commit;
