-- V0.7.7: Admin-managed backend AI model & routing configuration with
-- strict write-only Supabase Vault secret isolation (no plaintext keys in tables or client responses).
begin;

create table public.snapocr_backend_ai_config (
  id int primary key default 1 check (id = 1),
  vlm_enabled boolean not null default true,
  vlm_provider text not null default 'dashscope' check (vlm_provider in ('dashscope', 'custom_openai')),
  vlm_base_url text not null default 'https://dashscope.aliyuncs.com/compatible-mode/v1'
    check (vlm_base_url ~ '^https://[A-Za-z0-9._:/-]+$' and length(vlm_base_url) <= 200),
  vlm_model text not null default 'qwen-vl-max'
    check (vlm_model ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,95}$'),
  text_fallback_enabled boolean not null default true,
  text_provider text not null default 'deepseek' check (text_provider in ('deepseek', 'dashscope', 'custom_openai')),
  text_base_url text not null default 'https://api.deepseek.com/v1'
    check (text_base_url ~ '^https://[A-Za-z0-9._:/-]+$' and length(text_base_url) <= 200),
  text_model text not null default 'deepseek-chat'
    check (text_model ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,95}$'),
  comparison_model text not null default 'wan2.7-image-pro'
    check (comparison_model ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,95}$'),
  comparison_host text not null default 'dashscope.aliyuncs.com'
    check (comparison_host ~ '^[A-Za-z0-9.-]{3,120}$'),
  max_visual_pairs int not null default 5 check (max_visual_pairs between 0 and 10),
  request_timeout_seconds int not null default 45 check (request_timeout_seconds between 15 and 180),
  vlm_secret_mask text not null default '' check (length(vlm_secret_mask) <= 24),
  text_secret_mask text not null default '' check (length(text_secret_mask) <= 24),
  revision uuid not null default gen_random_uuid(),
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now()
);

insert into public.snapocr_backend_ai_config(id)
values (1)
on conflict (id) do nothing;

alter table public.snapocr_backend_ai_config enable row level security;
revoke all on public.snapocr_backend_ai_config from public, anon, authenticated;

-- Admin read RPC: returns non-secret config & masks only, never plaintext keys.
create or replace function public.snapocr_admin_backend_ai_config()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_cfg public.snapocr_backend_ai_config%rowtype;
  v_vault boolean := false;
begin
  perform public.snapocr_comparison_check_admin();
  select * into strict v_cfg from public.snapocr_backend_ai_config where id = 1;
  select exists(select 1 from information_schema.schemata where schema_name = 'vault') into v_vault;

  return jsonb_build_object(
    'vlm_enabled', v_cfg.vlm_enabled,
    'vlm_provider', v_cfg.vlm_provider,
    'vlm_base_url', v_cfg.vlm_base_url,
    'vlm_model', v_cfg.vlm_model,
    'text_fallback_enabled', v_cfg.text_fallback_enabled,
    'text_provider', v_cfg.text_provider,
    'text_base_url', v_cfg.text_base_url,
    'text_model', v_cfg.text_model,
    'comparison_model', v_cfg.comparison_model,
    'comparison_host', v_cfg.comparison_host,
    'max_visual_pairs', v_cfg.max_visual_pairs,
    'request_timeout_seconds', v_cfg.request_timeout_seconds,
    'vlm_secret_mask', v_cfg.vlm_secret_mask,
    'text_secret_mask', v_cfg.text_secret_mask,
    'vault_available', v_vault,
    'revision', v_cfg.revision,
    'updated_at', v_cfg.updated_at
  );
end;
$$;
revoke all on function public.snapocr_admin_backend_ai_config() from public, anon;
grant execute on function public.snapocr_admin_backend_ai_config() to authenticated;

-- Admin update RPC for model routing & runtime parameters with optimistic locking.
create or replace function public.snapocr_admin_update_backend_ai_config(
  p_revision uuid,
  p_payload jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_cfg public.snapocr_backend_ai_config%rowtype;
begin
  perform public.snapocr_comparison_check_admin();
  select * into strict v_cfg from public.snapocr_backend_ai_config where id = 1 for update;
  if v_cfg.revision <> p_revision then
    raise exception 'Refresh required' using errcode = '40001';
  end if;

  update public.snapocr_backend_ai_config
  set vlm_enabled = coalesce((p_payload->>'vlm_enabled')::boolean, vlm_enabled),
      vlm_provider = coalesce(nullif(btrim(p_payload->>'vlm_provider'), ''), vlm_provider),
      vlm_base_url = coalesce(nullif(btrim(p_payload->>'vlm_base_url'), ''), vlm_base_url),
      vlm_model = coalesce(nullif(btrim(p_payload->>'vlm_model'), ''), vlm_model),
      text_fallback_enabled = coalesce((p_payload->>'text_fallback_enabled')::boolean, text_fallback_enabled),
      text_provider = coalesce(nullif(btrim(p_payload->>'text_provider'), ''), text_provider),
      text_base_url = coalesce(nullif(btrim(p_payload->>'text_base_url'), ''), text_base_url),
      text_model = coalesce(nullif(btrim(p_payload->>'text_model'), ''), text_model),
      comparison_model = coalesce(nullif(btrim(p_payload->>'comparison_model'), ''), comparison_model),
      comparison_host = coalesce(nullif(btrim(p_payload->>'comparison_host'), ''), comparison_host),
      max_visual_pairs = coalesce((p_payload->>'max_visual_pairs')::int, max_visual_pairs),
      request_timeout_seconds = coalesce((p_payload->>'request_timeout_seconds')::int, request_timeout_seconds),
      revision = gen_random_uuid(),
      updated_by = auth.uid(),
      updated_at = clock_timestamp()
  where id = 1
  returning * into v_cfg;

  insert into public.snapocr_learning_audit(actor, subject, action, after_value)
  values (
    auth.uid(),
    'backend_ai_config',
    'update_backend_ai_config',
    jsonb_build_object(
      'vlm_model', v_cfg.vlm_model,
      'text_model', v_cfg.text_model,
      'comparison_model', v_cfg.comparison_model
    )::text
  );

  return jsonb_build_object('revision', v_cfg.revision);
end;
$$;
revoke all on function public.snapocr_admin_update_backend_ai_config(uuid, jsonb) from public, anon;
grant execute on function public.snapocr_admin_update_backend_ai_config(uuid, jsonb) to authenticated;

-- Write-only admin secret rotation RPC: stores encrypted key in Supabase Vault if installed,
-- and only saves a last-4 mask in snapocr_backend_ai_config. Never returns plaintext.
create or replace function public.snapocr_admin_set_backend_secret(
  p_slot text,
  p_secret text,
  p_revision uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_cfg public.snapocr_backend_ai_config%rowtype;
  v_clean text := btrim(coalesce(p_secret, ''));
  v_mask text := '';
  v_vault_name text;
  v_vault_exists boolean := false;
  v_existing_id uuid;
begin
  perform public.snapocr_comparison_check_admin();
  if p_slot not in ('dashscope_api_key', 'deepseek_api_key') then
    raise exception 'Invalid secret slot';
  end if;

  select * into strict v_cfg from public.snapocr_backend_ai_config where id = 1 for update;
  if v_cfg.revision <> p_revision then
    raise exception 'Refresh required' using errcode = '40001';
  end if;

  if length(v_clean) > 0 then
    if length(v_clean) < 8 or length(v_clean) > 256 then
      raise exception 'Invalid API key length';
    end if;
    v_mask := '****' || right(v_clean, 4);
  end if;

  v_vault_name := case when p_slot = 'dashscope_api_key'
    then 'snapocr_backend_dashscope_key'
    else 'snapocr_backend_deepseek_key' end;

  select exists(
    select 1 from information_schema.tables
    where table_schema = 'vault' and table_name = 'secrets'
  ) into v_vault_exists;

  if v_vault_exists then
    execute 'select id from vault.secrets where name = $1 limit 1' into v_existing_id using v_vault_name;
    if length(v_clean) = 0 then
      if v_existing_id is not null then
        execute 'delete from vault.secrets where id = $1' using v_existing_id;
      end if;
    elsif v_existing_id is not null then
      execute 'select vault.update_secret($1, $2, $3, $4)'
        using v_existing_id, v_clean, v_vault_name, 'SnapOCR admin-managed backend key';
    else
      execute 'select vault.create_secret($1, $2, $3)'
        using v_clean, v_vault_name, 'SnapOCR admin-managed backend key';
    end if;
  elsif length(v_clean) > 0 then
    raise exception 'Vault unavailable; configure key via server environment secrets';
  end if;

  update public.snapocr_backend_ai_config
  set vlm_secret_mask = case when p_slot = 'dashscope_api_key' then v_mask else vlm_secret_mask end,
      text_secret_mask = case when p_slot = 'deepseek_api_key' then v_mask else text_secret_mask end,
      revision = gen_random_uuid(),
      updated_by = auth.uid(),
      updated_at = clock_timestamp()
  where id = 1
  returning * into v_cfg;

  insert into public.snapocr_learning_audit(actor, subject, action, after_value)
  values (auth.uid(), p_slot, 'set_backend_secret', case when v_mask = '' then 'cleared_to_env' else v_mask end);

  return jsonb_build_object(
    'revision', v_cfg.revision,
    'mask', v_mask,
    'vault_used', v_vault_exists
  );
end;
$$;
revoke all on function public.snapocr_admin_set_backend_secret(text, text, uuid) from public, anon;
grant execute on function public.snapocr_admin_set_backend_secret(text, text, uuid) to authenticated;

-- Service-only runtime resolver for auto_tune.py / comparison.py (revoked from anon & authenticated).
create or replace function public.snapocr_resolve_backend_ai_runtime()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_cfg public.snapocr_backend_ai_config%rowtype;
  v_vault_ready boolean := false;
  v_vlm_key text := '';
  v_text_key text := '';
begin
  select * into strict v_cfg from public.snapocr_backend_ai_config where id = 1;
  select exists(
    select 1 from information_schema.views
    where table_schema = 'vault' and table_name = 'decrypted_secrets'
  ) into v_vault_ready;

  if v_vault_ready then
    execute 'select coalesce(decrypted_secret, '''') from vault.decrypted_secrets where name = $1 limit 1'
      into v_vlm_key using 'snapocr_backend_dashscope_key';
    execute 'select coalesce(decrypted_secret, '''') from vault.decrypted_secrets where name = $1 limit 1'
      into v_text_key using 'snapocr_backend_deepseek_key';
  end if;

  return jsonb_build_object(
    'vlm_enabled', v_cfg.vlm_enabled,
    'vlm_provider', v_cfg.vlm_provider,
    'vlm_base_url', v_cfg.vlm_base_url,
    'vlm_model', v_cfg.vlm_model,
    'vlm_api_key', coalesce(v_vlm_key, ''),
    'text_fallback_enabled', v_cfg.text_fallback_enabled,
    'text_provider', v_cfg.text_provider,
    'text_base_url', v_cfg.text_base_url,
    'text_model', v_cfg.text_model,
    'text_api_key', coalesce(v_text_key, ''),
    'comparison_model', v_cfg.comparison_model,
    'comparison_host', v_cfg.comparison_host,
    'max_visual_pairs', v_cfg.max_visual_pairs,
    'request_timeout_seconds', v_cfg.request_timeout_seconds
  );
end;
$$;
revoke all on function public.snapocr_resolve_backend_ai_runtime() from public, anon, authenticated;

commit;
