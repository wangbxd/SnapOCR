begin;

create table public.snapocr_comparison_config (
 agent text primary key references public.snapocr_agent_heads(agent),
 enabled boolean not null default false,
 manifest_sha text not null check (manifest_sha ~ '^[a-f0-9]{64}$'),
 approval_ref text not null check (length(approval_ref) between 1 and 100),
 expires_at timestamptz not null,
 ceiling_microcny bigint not null check (ceiling_microcny > 0),
 total_microcny bigint not null check (total_microcny >= ceiling_microcny),
 call_microcny bigint not null check (call_microcny between 1 and ceiling_microcny),
 model text not null check (model = 'wan2.7-image-pro'),
 timeout_seconds int not null check (timeout_seconds between 10 and 180)
);

create table public.snapocr_comparisons (
 id uuid primary key default gen_random_uuid(),
 agent text not null references public.snapocr_agent_heads(agent),
 baseline text not null references public.snapocr_agent_policies(version),
 candidate text not null references public.snapocr_agent_policies(version),
 manifest_sha text not null,
 approval_ref text not null,
 set_name text not null,
 model text not null,
 expires_at timestamptz not null,
 created_at timestamptz not null default now(),
 finished_at timestamptz,
 expected int not null check (expected between 3 and 30),
 status text not null default 'running' check (status in
   ('running','review','regression','missing','budget','uncertain','stopped','approved','rejected')),
 ceiling_microcny bigint not null,
 reserved_microcny bigint not null default 0 check (reserved_microcny >= 0 and reserved_microcny <= ceiling_microcny),
 unique(agent,baseline,candidate,manifest_sha)
);

create table public.snapocr_comparison_cases (
 batch uuid references public.snapocr_comparisons(id),
 sample text,
 scene text not null references public.snapocr_learning(scene),
 swap boolean not null default (random() < 0.5),
 status text not null default 'pending' check(status in ('pending','complete','missing','uncertain')),
 old_metrics jsonb,
 new_metrics jsonb,
 elapsed_ms integer,
 regression boolean not null default false,
 old_score int check (old_score between 1 and 5),
 new_score int check (new_score between 1 and 5),
 protection_ok boolean,
 reviewer uuid references auth.users(id) on delete set null,
 reviewed_at timestamptz,
 primary key(batch,sample)
);

create table public.snapocr_comparison_images (
 batch uuid,
 sample text,
 source bytea not null check(octet_length(source) between 1 and 300000),
 instruction text not null check(length(instruction) between 1 and 900),
 old_image bytea not null check(octet_length(old_image) between 1 and 300000),
 new_image bytea not null check(octet_length(new_image) between 1 and 300000),
 primary key(batch,sample),
 foreign key(batch,sample) references public.snapocr_comparison_cases(batch,sample)
);

-- A committed debit is the at-most-once boundary. A missing acknowledgement is never retried.
create table public.snapocr_comparison_calls (
 batch uuid,
 sample text,
 side text check(side in ('old','new')),
 reserved_microcny bigint not null check(reserved_microcny > 0),
 started_at timestamptz not null default now(),
 acknowledged_at timestamptz,
 client_request_id uuid not null unique,
 request_id text,
 provider_task_id text,
 usage jsonb,
 estimated_microcny bigint check(estimated_microcny >= 0),
 primary key(batch,sample,side),
 foreign key(batch,sample) references public.snapocr_comparison_cases(batch,sample)
);

alter table public.snapocr_comparison_config enable row level security;
alter table public.snapocr_comparisons enable row level security;
alter table public.snapocr_comparison_cases enable row level security;
alter table public.snapocr_comparison_images enable row level security;
alter table public.snapocr_comparison_calls enable row level security;
revoke all on public.snapocr_comparison_config,public.snapocr_comparisons,public.snapocr_comparison_cases,
 public.snapocr_comparison_images,public.snapocr_comparison_calls from public,anon,authenticated;

create function public.snapocr_comparison_cleanup() returns void
language plpgsql set search_path='' as $$
begin
 delete from public.snapocr_comparison_images i using public.snapocr_comparisons b
 where i.batch=b.id and (b.expires_at<=clock_timestamp() or not exists(
  select 1 from public.snapocr_comparison_config cfg where cfg.agent=b.agent and cfg.manifest_sha=b.manifest_sha
   and cfg.approval_ref=b.approval_ref and cfg.expires_at>clock_timestamp()
 ));
 update public.snapocr_comparisons set status='uncertain',finished_at=clock_timestamp()
 where status='running' and created_at<clock_timestamp()-interval '8 hours';
end $$;
revoke all on function public.snapocr_comparison_cleanup() from public,anon,authenticated;

create function public.snapocr_comparison_check_admin() returns void
language plpgsql security definer set search_path='' as $$
begin
 if not exists(select 1 from public.snapocr_admins where user_id=auth.uid()) then
  raise exception 'Admin required' using errcode='42501';
 end if;
end $$;
revoke all on function public.snapocr_comparison_check_admin() from public,anon,authenticated;

create function public.snapocr_admin_comparisons(p_agent text) returns jsonb
language plpgsql security definer set search_path='' as $$
begin
 perform public.snapocr_comparison_check_admin();
 return coalesce((select jsonb_agg((to_jsonb(b)-'approval_ref') || jsonb_build_object(
  'estimated_microcny',(select sum(estimated_microcny) from public.snapocr_comparison_calls where batch=b.id),
  'unpriced',(select count(*) from public.snapocr_comparison_calls where batch=b.id and estimated_microcny is null),'ready',b.status='approved' and exists(
  select 1 from public.snapocr_comparison_config cfg where cfg.agent=b.agent
    and cfg.manifest_sha=b.manifest_sha and cfg.approval_ref=b.approval_ref and cfg.model=b.model
    and least(cfg.expires_at,b.expires_at)>clock_timestamp()
 ),'scenes',(
   select jsonb_agg(to_jsonb(s) order by s.scene) from (
    select scene,count(*) expected,count(*) filter(where status='complete') paired,
      count(*) filter(where status in ('missing','uncertain')) failures,
      count(*) filter(where reviewed_at is not null) reviewed,sum(elapsed_ms) elapsed_ms,
      coalesce(sum((select sum(r.reserved_microcny) from public.snapocr_comparison_calls r
        where r.batch=c.batch and r.sample=c.sample)),0) reserved_microcny,
      round(avg(new_score-old_score),3) review_delta,
      round(avg((new_metrics->>'ocr')::numeric-(old_metrics->>'ocr')::numeric)
        filter(where reviewed_at is not null or b.status<>'review'),4) ocr_delta,
      round(avg((new_metrics->>'ssim')::numeric-(old_metrics->>'ssim')::numeric)
        filter(where reviewed_at is not null or b.status<>'review'),4) ssim_delta
    from public.snapocr_comparison_cases c where c.batch=b.id group by scene
   ) s
 ),'cases',(select jsonb_agg(jsonb_build_object('sample',c.sample,'scene',c.scene,'status',c.status,
    'reviewed',c.reviewed_at is not null,'regression',c.regression,'elapsed_ms',c.elapsed_ms) order by c.scene,c.sample)
   from public.snapocr_comparison_cases c where c.batch=b.id)) order by b.created_at desc)
 from (select * from public.snapocr_comparisons where agent=p_agent order by created_at desc limit 8) b),'[]');
end $$;
revoke all on function public.snapocr_admin_comparisons(text) from public,anon;
grant execute on function public.snapocr_admin_comparisons(text) to authenticated;

create function public.snapocr_admin_comparison_case(p_batch uuid,p_sample text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
 perform public.snapocr_comparison_check_admin();
 select jsonb_build_object('instruction',i.instruction,'source',encode(i.source,'base64'),
   'a',encode(case when c.swap then i.new_image else i.old_image end,'base64'),
   'b',encode(case when c.swap then i.old_image else i.new_image end,'base64'),
   'reviewable',b.status='review' and c.reviewed_at is null,
   'seconds_remaining',greatest(1,ceil(extract(epoch from least(b.expires_at,cfg.expires_at)-clock_timestamp()))::bigint),
   'a_variant',case when b.status in ('running','review') and c.reviewed_at is null then null when c.swap then 'new' else 'old' end,
   'old_metrics',case when c.reviewed_at is not null or b.status not in ('running','review') then c.old_metrics end,
   'new_metrics',case when c.reviewed_at is not null or b.status not in ('running','review') then c.new_metrics end)
 into result from public.snapocr_comparison_images i
 join public.snapocr_comparison_cases c using(batch,sample)
 join public.snapocr_comparisons b on b.id=i.batch
 join public.snapocr_comparison_config cfg on cfg.agent=b.agent and cfg.manifest_sha=b.manifest_sha
  and cfg.approval_ref=b.approval_ref
 where i.batch=p_batch and i.sample=p_sample and least(b.expires_at,cfg.expires_at)>clock_timestamp();
 if result is null then raise exception 'Comparison images unavailable'; end if;
 return result;
end $$;
revoke all on function public.snapocr_admin_comparison_case(uuid,text) from public,anon;
grant execute on function public.snapocr_admin_comparison_case(uuid,text) to authenticated;

create function public.snapocr_admin_comparison_rate(
 p_batch uuid,p_sample text,p_a int,p_b int,p_protected boolean
) returns void
language plpgsql security definer set search_path='' as $$
declare batch_row public.snapocr_comparisons%rowtype;
begin
 perform public.snapocr_comparison_check_admin();
 if p_a is null or p_b is null or p_a not between 1 and 5 or p_b not between 1 and 5
    or p_protected is null then raise exception 'Invalid review'; end if;
 select * into strict batch_row from public.snapocr_comparisons where id=p_batch for update;
 if batch_row.status<>'review' or batch_row.expires_at<=clock_timestamp()
   or not exists(select 1 from public.snapocr_comparison_config cfg
       where cfg.agent=batch_row.agent and cfg.manifest_sha=batch_row.manifest_sha
       and cfg.approval_ref=batch_row.approval_ref
       and cfg.expires_at>clock_timestamp())
 then raise exception 'Comparison no longer reviewable'; end if;
 update public.snapocr_comparison_cases c
 set old_score=case when c.swap then p_b else p_a end,
     new_score=case when c.swap then p_a else p_b end,
     reviewer=auth.uid(),reviewed_at=clock_timestamp(),protection_ok=p_protected
 where c.batch=p_batch and c.sample=p_sample and c.status='complete' and c.reviewed_at is null
  and exists(select 1 from public.snapocr_comparison_images i where i.batch=c.batch and i.sample=c.sample);
 if not found then raise exception 'Case already reviewed or unavailable'; end if;
 insert into public.snapocr_learning_audit(actor,subject,action,after_value)
 values(auth.uid(),batch_row.agent,'comparison_review',p_batch::text||'/'||p_sample);
 if exists(select 1 from public.snapocr_comparison_cases where batch=p_batch and reviewed_at is null) then return; end if;
 update public.snapocr_comparisons b set status=case when exists(
   select 1 from public.snapocr_comparison_cases where batch=p_batch and
    (status<>'complete' or regression or protection_ok is distinct from true or new_score<old_score or new_score<3)
 ) then 'rejected' else 'approved' end where b.id=p_batch;
end $$;
revoke all on function public.snapocr_admin_comparison_rate(uuid,text,int,int,boolean) from public,anon;
grant execute on function public.snapocr_admin_comparison_rate(uuid,text,int,int,boolean) to authenticated;

create or replace function public.snapocr_claim_learning(p_daily_cap int) returns table(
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
 and exists(select 1 from public.snapocr_agent_heads h where h.agent=q.agent and h.draft is null and h.trial is null)
 and not exists(select 1 from public.snapocr_learning x where x.agent=q.agent and x.state='running')
 order by q.queued_at,q.scene limit 1 for update skip locked;
 if not found then return; end if;
 job_scene:=slot.scene; job_limit:=slot.threshold; job_token:=gen_random_uuid();
 select h.live,h.revision into base_version,head_revision
 from public.snapocr_agent_heads h where h.agent=slot.agent;
 update public.snapocr_learning set state='running',started_at=now(),token=job_token,last_limit=job_limit where scene=slot.scene;
 insert into public.snapocr_learning_audit(subject,action,after_value) values(slot.scene,'claim',job_limit::text);
 return next;
end $$;
revoke all on function public.snapocr_claim_learning(int) from public,anon,authenticated;

-- Put the gate below both administrator RPCs and the legacy worker's direct writes.
create function public.snapocr_comparison_gate() returns trigger language plpgsql set search_path='' as $$
declare target text;
begin
 if new.trial is not null and new.trial is distinct from old.trial then
  target:=new.trial;
 elsif old.trial is not null and new.live=old.trial and new.live is distinct from old.live then
  target:=new.live;
 else return new;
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
    and not exists(select 1 from public.snapocr_learning l where l.agent=b.agent and
      (select count(*) from public.snapocr_comparison_cases c where c.batch=b.id and c.scene=l.scene)<3)
 ) then raise exception 'Approved paired comparison required'; end if;
 return new;
end $$;
revoke all on function public.snapocr_comparison_gate() from public,anon,authenticated;
create trigger snapocr_comparison_admission before update on public.snapocr_agent_heads
 for each row execute function public.snapocr_comparison_gate();

alter function public.snapocr_admin_learning(text,uuid,text,text) rename to snapocr_admin_learning_v073;
revoke all on function public.snapocr_admin_learning_v073(text,uuid,text,text) from public,anon,authenticated;
create function public.snapocr_admin_learning(p_subject text,p_revision uuid,p_action text,p_value text)
returns void language plpgsql security definer set search_path='' as $$
begin
 if p_action<>'discard_draft' then
  perform public.snapocr_admin_learning_v073(p_subject,p_revision,p_action,p_value);
  return;
 end if;
 perform public.snapocr_comparison_check_admin();
 update public.snapocr_agent_heads set draft=null,revision=gen_random_uuid()
 where agent=p_subject and revision=p_revision and draft=p_value;
 if not found then raise exception 'Refresh required' using errcode='40001'; end if;
 insert into public.snapocr_learning_audit(actor,subject,action,before_value)
 values(auth.uid(),p_subject,p_action,p_value);
end $$;
revoke all on function public.snapocr_admin_learning(text,uuid,text,text) from public,anon;
grant execute on function public.snapocr_admin_learning(text,uuid,text,text) to authenticated;

-- Deploy after v073 dispatch. Cleanup also runs on every worker poll.
do $$
begin
 if exists(select 1 from pg_extension where extname='pg_cron') then
  perform cron.schedule('snapocr-comparison-cleanup','17 * * * *','select public.snapocr_comparison_cleanup()');
 end if;
end $$;
commit;
