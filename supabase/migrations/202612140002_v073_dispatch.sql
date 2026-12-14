-- Supabase only. Provision snapocr_actions_token in Vault after main is ready.
begin;
create extension if not exists pg_cron;
create extension if not exists http with schema extensions;
create function public.snapocr_dispatch_learning() returns void
language plpgsql security definer set search_path='' as $$
declare credential text; code int; started timestamptz:=clock_timestamp();
begin
 if not pg_try_advisory_xact_lock(733053) then return; end if;
 if not exists(select 1 from public.snapocr_learning where state='queued') then return; end if;
 -- One wake-up covers all queued scenes. Back off after failures or delayed runners.
 if exists(select 1 from public.snapocr_learning_audit where action='dispatch'
   and at_time>started-case when after_value like '2%' then interval '30 minutes' else interval '10 minutes' end
   and (after_value not like '2%' or at_time>=(select max(queued_at) from public.snapocr_learning where state='queued')))
 then return; end if;
 if (select count(*) from public.snapocr_learning_audit where action='claim'
    and at_time>=date_trunc('day',now() at time zone interval '+08:00') at time zone interval '+08:00')>=20
 then return; end if;
 begin
  select decrypted_secret into credential from vault.decrypted_secrets where name='snapocr_actions_token';
  if nullif(credential,'') is null then return; end if;
  select status into code from extensions.http((
   'POST','https://api.github.com/repos/wangbxd/SnapOCR/actions/workflows/agent-policy-auto-tune.yml/dispatches',
   array[extensions.http_header('Authorization','Bearer '||credential),
         extensions.http_header('Accept','application/vnd.github+json'),
         extensions.http_header('User-Agent','SnapOCR-learning')],
   'application/json','{"ref":"main"}')::extensions.http_request);
 exception when others then
  code:=0;
 end;
 insert into public.snapocr_learning_audit(at_time,subject,action,after_value)
 values(started,'queue','dispatch',coalesce(code,0)::text);
end $$;
revoke all on function public.snapocr_dispatch_learning() from public,anon,authenticated;
select cron.schedule('snapocr-wake','* * * * *','select public.snapocr_dispatch_learning()');
commit;
