-- V0.8.4: Register doc_scan learning slot (photo Agent) and forward optional top-level doc_params in active policy.
begin;

alter table public.snapocr_eval_samples
  drop constraint snapocr_eval_samples_scene_tag_check,
  add constraint snapocr_eval_samples_scene_tag_check check (scene_tag in (
    'document', 'embossed', 'curved_pack', 'receipt', 'signage', 'translation', 'ocr_post',
    'photo_remove', 'photo_replace', 'photo_background', 'photo_global', 'photo_local', 'doc_scan'
  ));

insert into public.snapocr_learning(scene, agent)
values ('doc_scan', 'photo')
on conflict (scene) do nothing;

select public.snapocr_reconcile('doc_scan');

create or replace function public.snapocr_get_active_policy(
  p_client_version text default '1.5.0',
  p_platform text default 'ios'
)
returns jsonb
language sql
security definer
set search_path = ''
as $$
 with active as (
  select h.agent, p.* from public.snapocr_agent_heads h
  cross join lateral (
   select ap.* from public.snapocr_agent_policies ap
   where public.snapocr_semver_gte(p_client_version, ap.min_client_version)
   and (ap.version = h.live or (ap.version = h.trial and exists(
    select 1 from public.snapocr_eval_invites where user_id = auth.uid() and enabled)))
   order by (ap.version = h.trial) desc limit 1
  ) p
 ),
 ocr_cfg as (
  select a.policy_json->'ocr_params' as ocr_params
  from active a
  where a.agent = 'text'
    and jsonb_typeof(a.policy_json->'ocr_params') = 'object'
  limit 1
 ),
 doc_cfg as (
  select a.policy_json->'doc_params' as doc_params
  from active a
  where a.agent = 'photo'
    and jsonb_typeof(a.policy_json->'doc_params') = 'object'
  limit 1
 )
 select jsonb_build_object(
  'version', string_agg(version, ' / ' order by agent desc),
  'rollout_stage', case when bool_or(rollout_stage = 'canary_invited') then 'canary_invited' else 'production' end,
  'published_at', max(published_at),
  'min_client_version', max(min_client_version),
  'policy_json',
    jsonb_build_object(
      'scenes', (
        select jsonb_object_agg(s.key, s.value)
        from active a
        cross join lateral jsonb_each(a.policy_json->'scenes') s
        join public.snapocr_learning l on l.agent = a.agent and l.scene = s.key
      )
    ) || coalesce(
      (select jsonb_build_object('ocr_params', ocr_params) from ocr_cfg),
      '{}'::jsonb
    ) || coalesce(
      (select jsonb_build_object('doc_params', doc_params) from doc_cfg),
      '{}'::jsonb
    )
 )
 from active;
$$;

commit;
