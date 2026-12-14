-- Apply once, with v0.7.2 auto-tune stopped. Keep the existing policy rows for legacy reads.
begin;
create table public.snapocr_agent_heads (
 agent text primary key check(agent in ('text','photo')),
 live text not null references public.snapocr_agent_policies(version),
 previous text references public.snapocr_agent_policies(version),
 draft text references public.snapocr_agent_policies(version),
 trial text references public.snapocr_agent_policies(version),
 revision uuid not null default gen_random_uuid()
);
insert into public.snapocr_agent_heads(agent,live,trial)
select kind,
 (select version from public.snapocr_agent_policies where rollout_stage='production' order by published_at desc limit 1),
 (select version from public.snapocr_agent_policies where rollout_stage='canary_invited' order by published_at desc limit 1)
from unnest(array['text','photo']) kind;

-- A single persistent slot per scene. Do not keep any user data in the queue.
create table public.snapocr_learning (
 scene text primary key,
 agent text not null references public.snapocr_agent_heads(agent),
 threshold int not null default 5 check(threshold between 1 and 30),
 revision uuid not null default gen_random_uuid(),
 state text not null default 'waiting' check(state in ('waiting','queued','running','review')),
 queued_at timestamptz, started_at timestamptz, token uuid,
 last_limit int, failures int not null default 0
);
insert into public.snapocr_learning(scene,agent)
select s,case when s like 'photo%' then 'photo' else 'text' end
from unnest(array['document','embossed','curved_pack','receipt','signage','translation',
 'photo_remove','photo_replace','photo_background','photo_global']) s;
create table public.snapocr_learning_audit (
 at_time timestamptz not null default now(), actor uuid, subject text not null,
 action text not null, before_value text, after_value text
);
alter table public.snapocr_agent_heads enable row level security;
alter table public.snapocr_learning enable row level security;
alter table public.snapocr_learning_audit enable row level security;
revoke all on public.snapocr_agent_heads, public.snapocr_learning, public.snapocr_learning_audit from public,anon,authenticated;
create index snapocr_learning_pending_idx on public.snapocr_eval_samples(scene_tag,created_at,id) where status='pending_review';

create function public.snapocr_reconcile(p_scene text) returns void
language plpgsql security definer set search_path='' as $$
declare slot public.snapocr_learning%rowtype; ready boolean;
begin
 select * into slot from public.snapocr_learning where scene=p_scene for update;
 if not found or slot.state in ('running','review') then return; end if;
 select count(*)>=slot.threshold into ready from public.snapocr_eval_samples
 where scene_tag=p_scene and status='pending_review';
 if ready and slot.state='waiting' then
   update public.snapocr_learning set state='queued',queued_at=clock_timestamp() where scene=p_scene;
   perform pg_notify('snapocr_ready','ready');
 elsif not ready and slot.state='queued' then
   update public.snapocr_learning set state='waiting',queued_at=null where scene=p_scene;
 end if;
end $$;
revoke all on function public.snapocr_reconcile(text) from public,anon,authenticated;

create function public.snapocr_sample_changed() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 if tg_op<>'INSERT' and old.status='pending_review' then perform public.snapocr_reconcile(old.scene_tag); end if;
 if tg_op<>'DELETE' and new.status='pending_review' then perform public.snapocr_reconcile(new.scene_tag); end if;
 return null;
end $$;
revoke all on function public.snapocr_sample_changed() from public,anon,authenticated;
create trigger snapocr_learning_event after insert or delete or update of status,scene_tag
 on public.snapocr_eval_samples for each row execute function public.snapocr_sample_changed();
select public.snapocr_reconcile(scene) from public.snapocr_learning;

-- Serialized claim, with at most one in-flight call per Agent. Ambiguous crashes require review.
create function public.snapocr_claim_learning(p_daily_cap int) returns table(
 job_scene text,job_limit int,job_token uuid,base_version text,head_revision uuid)
language plpgsql set search_path='' as $$
declare slot public.snapocr_learning%rowtype;
begin
 perform pg_advisory_xact_lock(733052);
 update public.snapocr_learning set state='review',token=null,failures=failures+1,revision=gen_random_uuid()
 where state='running' and started_at<now()-interval '15 minutes';
 if (select count(*) from public.snapocr_learning_audit where action='claim'
     and at_time>=date_trunc('day',now() at time zone interval '+08:00') at time zone interval '+08:00')>=p_daily_cap then return; end if;
 select q.* into slot from public.snapocr_learning q where q.state='queued'
 and not exists(select 1 from public.snapocr_learning x where x.agent=q.agent and x.state='running')
 order by q.queued_at,q.scene limit 1 for update skip locked;
 if not found then return; end if;
 job_scene:=slot.scene; job_limit:=slot.threshold; job_token:=gen_random_uuid();
 select coalesce(h.trial,h.live),h.revision into base_version,head_revision
 from public.snapocr_agent_heads h where h.agent=slot.agent;
 update public.snapocr_learning set state='running',started_at=now(),token=job_token,last_limit=job_limit where scene=slot.scene;
 insert into public.snapocr_learning_audit(subject,action,after_value) values(slot.scene,'claim',job_limit::text);
 return next;
end $$;
revoke all on function public.snapocr_claim_learning(int) from public,anon,authenticated;

create table public.snapocr_trial_votes (
 voter uuid references auth.users(id) on delete cascade,
 agent text references public.snapocr_agent_heads(agent),
 version text references public.snapocr_agent_policies(version),
 rating int not null check(rating in (-1,1)),
 primary key(voter,agent,version)
);
alter table public.snapocr_trial_votes enable row level security;
revoke all on public.snapocr_trial_votes from public,anon,authenticated;

-- Wrap the existing administrator read RPC to keep the previous client contract.
alter function public.snapocr_admin_overview() rename to snapocr_admin_overview_v072;
revoke all on function public.snapocr_admin_overview_v072() from public,anon,authenticated;
create function public.snapocr_admin_overview() returns jsonb
language plpgsql security definer set search_path='' as $$
declare original jsonb;
begin
 original:=public.snapocr_admin_overview_v072(); -- checks auth.uid() against snapocr_admins
 return original || jsonb_build_object('learning',(
  select jsonb_agg(to_jsonb(q) - 'token' || jsonb_build_object(
   'pending',coalesce((original->'pending_sample_counts'->>q.scene)::int,0),
   'processed',coalesce(stats.processed,0),'images',coalesce(stats.images,0),
   'last_path',stats.path,'recent',stats.recent) order by q.scene)
  from public.snapocr_learning q
  cross join lateral (
   select sum((a->>'selected')::int) processed,sum((a->>'images')::int) images,
     (array_agg(a->>'path' order by created_at desc))[1] as path,
     (array_agg((a->>'selected')::int order by created_at desc))[1:5] as recent
   from (select created_at,diff_json->'analysis'->q.scene a from public.snapocr_agent_upgrade_logs
    where (diff_json->'analysis') ? q.scene) d
  ) stats),
 'heads',(select jsonb_agg(to_jsonb(h) || jsonb_build_object(
   'positive',(select count(*) from public.snapocr_trial_votes v where v.agent=h.agent and v.version=h.trial and rating=1),
   'negative',(select count(*) from public.snapocr_trial_votes v where v.agent=h.agent and v.version=h.trial and rating=-1),
   'trend',(select jsonb_agg(jsonb_build_object('day',to_char(d.dt,'MM/DD'),'total',(
     select coalesce(sum((l.diff_json->'analysis'->q.scene->>'selected')::int),0)
     from public.snapocr_agent_upgrade_logs l join public.snapocr_learning q on q.agent=h.agent
     where (l.created_at at time zone interval '+08:00')::date=d.dt
   )) order by d.dt) from (select (now() at time zone interval '+08:00')::date-i dt from generate_series(0,6) i) d)
 ) order by agent) from public.snapocr_agent_heads h));
end $$;
revoke all on function public.snapocr_admin_overview() from public,anon;
grant execute on function public.snapocr_admin_overview() to authenticated;

create function public.snapocr_admin_learning(p_subject text,p_revision uuid,p_action text,p_value text)
returns void language plpgsql security definer set search_path='' as $$
declare slot public.snapocr_learning%rowtype; h public.snapocr_agent_heads%rowtype;
 old_value text; next_value text;
begin
 if not exists(select 1 from public.snapocr_admins where user_id=auth.uid()) then
  raise exception 'Admin required' using errcode='42501'; end if;
 if p_action in ('threshold','resume') then
  select * into slot from public.snapocr_learning where scene=p_subject and revision=p_revision for update;
  if not found then raise exception 'Refresh required' using errcode='40001'; end if;
  if p_action='threshold' then
   if p_value is null or p_value !~ '^([1-9]|[12][0-9]|30)$' then raise exception 'Invalid threshold'; end if;
   old_value:=slot.threshold::text; next_value:=p_value;
   update public.snapocr_learning set threshold=p_value::int,revision=gen_random_uuid() where scene=p_subject;
  else
   if slot.state<>'review' then raise exception 'Not paused'; end if;
   old_value:='review'; next_value:='waiting';
   update public.snapocr_learning set state='waiting',revision=gen_random_uuid() where scene=p_subject;
  end if;
  perform public.snapocr_reconcile(p_subject);
 else
  select * into h from public.snapocr_agent_heads where agent=p_subject and revision=p_revision for update;
  if not found then raise exception 'Refresh required' using errcode='40001'; end if;
  old_value:=coalesce(h.trial,h.live);
  if p_action='trial' and h.draft=p_value and h.trial is null then
   update public.snapocr_agent_heads set trial=draft,draft=null,revision=gen_random_uuid() where agent=p_subject;
   next_value:=h.draft;
  elsif p_action='promote' and h.trial=p_value then
   update public.snapocr_agent_heads set previous=live,live=trial,trial=null,revision=gen_random_uuid() where agent=p_subject;
   next_value:=h.trial;
  elsif p_action='discard' and h.trial=p_value then
   update public.snapocr_agent_heads set trial=null,revision=gen_random_uuid() where agent=p_subject;
   next_value:=h.live;
  elsif p_action='rollback' and h.trial is null and h.previous=p_value then
   update public.snapocr_agent_heads set live=previous,previous=null,revision=gen_random_uuid() where agent=p_subject;
   next_value:=h.previous;
  else raise exception 'Invalid transition'; end if;
  update public.snapocr_agent_policies p set rollout_stage=case
   when exists(select 1 from public.snapocr_agent_heads where live=p.version) then 'production'
   when exists(select 1 from public.snapocr_agent_heads where trial=p.version) then 'canary_invited'
   else 'rolled_back' end where p.version in (old_value,next_value,h.live);
  insert into public.snapocr_agent_upgrade_logs(trigger_source,baseline_version,candidate_version,rollout_stage,status,summary)
  values('admin_app',old_value,next_value,case when p_action='trial' then 'canary_invited' else 'production' end,p_action,p_subject||' '||p_action);
 end if;
 insert into public.snapocr_learning_audit(actor,subject,action,before_value,after_value)
 values(auth.uid(),p_subject,p_action,old_value,next_value);
end $$;
revoke all on function public.snapocr_admin_learning(text,uuid,text,text) from public,anon;
grant execute on function public.snapocr_admin_learning(text,uuid,text,text) to authenticated;
revoke execute on function public.snapocr_admin_set_policy_stage(text,text) from public,anon,authenticated;

create or replace function public.snapocr_get_active_policy(p_client_version text default '1.5.0',p_platform text default 'ios')
returns jsonb language sql security definer set search_path='' as $$
 with active as (
  select h.agent, p.* from public.snapocr_agent_heads h
  cross join lateral (
   select ap.* from public.snapocr_agent_policies ap
   where public.snapocr_semver_gte(p_client_version,ap.min_client_version)
   and (ap.version=h.live or (ap.version=h.trial and exists(
    select 1 from public.snapocr_eval_invites where user_id=auth.uid() and enabled)))
   order by (ap.version=h.trial) desc limit 1
  ) p
 )
 select jsonb_build_object('version',string_agg(version,' / ' order by agent desc),
  'rollout_stage',case when bool_or(rollout_stage='canary_invited') then 'canary_invited' else 'production' end,
  'published_at',max(published_at),'min_client_version',max(min_client_version),
  'policy_json',jsonb_build_object('scenes',(select jsonb_object_agg(s.key,s.value)
   from active a cross join lateral jsonb_each(a.policy_json->'scenes') s
   join public.snapocr_learning l on l.agent=a.agent and l.scene=s.key)))
 from active;
$$;
create function public.snapocr_trial_feedback(p_loaded text,p_agent text default null,p_rating int default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare target text;
begin
 if not exists(select 1 from public.snapocr_eval_invites where user_id=auth.uid() and enabled) then
  raise exception 'Invite required' using errcode='42501'; end if;
 perform 1 from public.snapocr_agent_heads order by agent for share;
 if p_loaded is distinct from (public.snapocr_get_active_policy('1.6.3')->>'version') then
  raise exception 'Refresh required'; end if;
 if p_agent is not null then
  select trial into strict target from public.snapocr_agent_heads where agent=p_agent and trial is not null;
  if target<>split_part(p_loaded,' / ',case when p_agent='text' then 1 else 2 end) then raise exception 'Inactive trial'; end if;
  if p_rating=0 then
   delete from public.snapocr_trial_votes where voter=auth.uid() and agent=p_agent and version=target;
  else
   insert into public.snapocr_trial_votes values(auth.uid(),p_agent,target,p_rating)
   on conflict(voter,agent,version) do update set rating=excluded.rating;
  end if;
 end if;
 return coalesce((select jsonb_object_agg(h.agent,coalesce(v.rating,0))
 from public.snapocr_agent_heads h left join public.snapocr_trial_votes v
 on v.agent=h.agent and v.version=h.trial and v.voter=auth.uid()
 where h.trial=split_part(p_loaded,' / ',case when h.agent='text' then 1 else 2 end)),'{}');
end $$;
revoke all on function public.snapocr_trial_feedback(text,text,int) from public,anon;
grant execute on function public.snapocr_trial_feedback(text,text,int) to authenticated;
commit;
