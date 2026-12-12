-- V0.6.0 Stage 3: Remote lightweight orchestration agent policies with canary & rollback support

create or replace function public.snapocr_valid_agent_policy(value jsonb)
returns boolean
language sql
immutable
set search_path = ''
as $$
    select
        jsonb_typeof(value) = 'object'
        and octet_length(value::text) <= 32768
        and value::text !~* 'https?://'
        and value::text !~* 'sk-[A-Za-z0-9_-]{8,}'
        and (value ? 'scenes')
        and jsonb_typeof(value->'scenes') = 'object';
$$;

revoke all on function public.snapocr_valid_agent_policy(jsonb) from public, anon, authenticated;

create or replace function public.snapocr_semver_gte(client_ver text, min_ver text)
returns boolean
language plpgsql
immutable
set search_path = ''
as $$
declare
    c_parts integer[];
    m_parts integer[];
    i integer;
    c_val integer;
    m_val integer;
begin
    c_parts := array(
        select coalesce(nullif(regexp_replace(part, '[^0-9]', '', 'g'), '')::integer, 0)
        from unnest(string_to_array(coalesce(client_ver, '0.0.0'), '.')) as part
    );
    m_parts := array(
        select coalesce(nullif(regexp_replace(part, '[^0-9]', '', 'g'), '')::integer, 0)
        from unnest(string_to_array(coalesce(min_ver, '0.0.0'), '.')) as part
    );

    for i in 1..greatest(coalesce(array_length(c_parts, 1), 0), coalesce(array_length(m_parts, 1), 0), 3) loop
        c_val := coalesce(c_parts[i], 0);
        m_val := coalesce(m_parts[i], 0);
        if c_val > m_val then
            return true;
        elsif c_val < m_val then
            return false;
        end if;
    end loop;

    return true;
end;
$$;

revoke all on function public.snapocr_semver_gte(text, text) from public, anon, authenticated;

create table if not exists public.snapocr_agent_policies (
    version text primary key check (version ~ '^[0-9]{4}\.[0-9]{1,2}\.[0-9]+([a-z0-9._-]{0,16})?$'),
    min_client_version text not null default '1.5.0' check (min_client_version ~ '^[0-9]+\.[0-9]+\.[0-9]+$'),
    rollout_stage text not null default 'draft' check (rollout_stage in ('draft', 'canary_invited', 'production', 'rolled_back')),
    policy_json jsonb not null check (public.snapocr_valid_agent_policy(policy_json)),
    rollback_to text references public.snapocr_agent_policies (version),
    published_at timestamptz not null default now(),
    notes text not null default '' check (char_length(notes) <= 500)
);

create index if not exists snapocr_agent_policies_stage_pub_idx
    on public.snapocr_agent_policies (rollout_stage, published_at desc);

alter table public.snapocr_agent_policies enable row level security;
revoke all on public.snapocr_agent_policies from public, anon, authenticated;

-- Read-only RPC for clients (anon + authenticated). Invited users receive canary_invited if available.
create or replace function public.snapocr_get_active_policy(
    p_client_version text default '1.5.0',
    p_platform text default 'ios'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    owner_id uuid := auth.uid();
    is_invited boolean := false;
    selected public.snapocr_agent_policies%rowtype;
begin
    if owner_id is not null then
        select exists (
            select 1
            from public.snapocr_eval_invites inv
            where inv.user_id = owner_id
              and inv.enabled = true
        ) into is_invited;
    end if;

    if is_invited then
        select * into selected
        from public.snapocr_agent_policies
        where rollout_stage = 'canary_invited'
          and public.snapocr_semver_gte(p_client_version, min_client_version)
        order by published_at desc
        limit 1;
    end if;

    if not found then
        select * into selected
        from public.snapocr_agent_policies
        where rollout_stage = 'production'
          and public.snapocr_semver_gte(p_client_version, min_client_version)
        order by published_at desc
        limit 1;
    end if;

    if not found then
        return jsonb_build_object(
            'version', null,
            'rollout_stage', null,
            'policy_json', null
        );
    end if;

    return jsonb_build_object(
        'version', selected.version,
        'min_client_version', selected.min_client_version,
        'rollout_stage', selected.rollout_stage,
        'published_at', selected.published_at,
        'policy_json', selected.policy_json
    );
end;
$$;

revoke all on function public.snapocr_get_active_policy(text, text) from public;
grant execute on function public.snapocr_get_active_policy(text, text) to anon, authenticated;

-- Seed initial production baseline policy (v2026.12.1)
insert into public.snapocr_agent_policies (
    version,
    min_client_version,
    rollout_stage,
    policy_json,
    notes
)
values (
    '2026.12.1',
    '1.5.0',
    'production',
    '{
      "scenes": {
        "document": {
          "prompt_template": "只编辑目标位置，严格匹配白底文档原字的字体、字号、墨色深浅与行距，保持纸面纹理与周边文字完全不动。",
          "crop_margin_ratio": 0.40,
          "feather_ratio": 0.10,
          "recommended_models": ["qwen-image-edit-plus", "doubao-seedream-4-5-251128", "gpt-image-1"],
          "timeout_seconds": 35
        },
        "embossed": {
          "prompt_template": "只编辑目标位置，精准还原塑料或金属表面的凹凸立体浮雕、高光边缘与投影方向，保持原材质反光不变。",
          "crop_margin_ratio": 0.48,
          "feather_ratio": 0.14,
          "recommended_models": ["doubao-seedream-4-5-251128", "qwen-image-edit-plus", "gpt-image-1"],
          "timeout_seconds": 45
        },
        "curved_pack": {
          "prompt_template": "只编辑目标位置，使替换文字顺应瓶身或包装曲面透视弯曲，匹配包装印刷油墨、光泽与环境光影。",
          "crop_margin_ratio": 0.50,
          "feather_ratio": 0.14,
          "recommended_models": ["doubao-seedream-4-5-251128", "qwen-image-edit-plus", "gpt-image-1"],
          "timeout_seconds": 45
        },
        "receipt": {
          "prompt_template": "只编辑目标位置，模仿热敏小票点阵或针打字体的笔画粗细、微弱褪色与纸张噪点，严格对齐列宽与小数点。",
          "crop_margin_ratio": 0.36,
          "feather_ratio": 0.09,
          "recommended_models": ["qwen-image-edit-plus", "doubao-seedream-4-5-251128", "gpt-image-1"],
          "timeout_seconds": 35
        },
        "signage": {
          "prompt_template": "只编辑目标位置，逐字模仿招牌艺术字的字体风格、描边、立体阴影、材质肌理与透视角度，周边背景严禁改动。",
          "crop_margin_ratio": 0.52,
          "feather_ratio": 0.14,
          "recommended_models": ["doubao-seedream-4-5-251128", "qwen-image-edit-plus", "gpt-image-1"],
          "timeout_seconds": 45
        },
        "translation": {
          "prompt_template": "将图中文字无痕翻译并替换为目标语言，自动适配原有排版区域、字体风格、配色与背景纹理，严禁改变画面主体。",
          "crop_margin_ratio": 0.40,
          "feather_ratio": 0.12,
          "recommended_models": ["qwen-image-edit-plus", "doubao-seedream-4-5-251128", "gpt-image-1"],
          "timeout_seconds": 50
        }
      }
    }'::jsonb,
    'V0.6.0 initial production baseline orchestration policy'
)
on conflict (version) do nothing;
