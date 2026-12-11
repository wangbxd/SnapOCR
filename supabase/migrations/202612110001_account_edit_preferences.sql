create table public.snapocr_account_edit_preferences (
    user_id uuid primary key references auth.users (id) on delete cascade,
    enabled boolean not null default false,
    revision bigint not null default 0,
    snapshot jsonb not null default '{}'::jsonb
);

alter table public.snapocr_account_edit_preferences enable row level security;
revoke all on public.snapocr_account_edit_preferences from public, anon, authenticated;

create function public.snapocr_valid_edit_preferences(value jsonb)
returns boolean
language sql immutable
set search_path = ''
as $$
    select case when jsonb_typeof(value) = 'object' and octet_length(value::text) < 1024
        then not exists (
            select 1
            from jsonb_each(value) as field(key, item)
            where not coalesce(case key
                when 'provider' then item in ('"doubao"', '"openai"', '"wanx"')
                when 'font' then item in ('"黑体"', '"宋体"', '"海报粗体"', '"综艺粗体"', '"特粗圆体"', '"特粗黑体"')
                when 'model' then jsonb_typeof(item) = 'string'
                    and (value->>'model') ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,95}$'
                    and (value->>'model') !~* '^sk-'
                when 'preferAI' then jsonb_typeof(item) = 'boolean'
                when 'analyzeStyle' then jsonb_typeof(item) = 'boolean'
                when 'autoMatchStyle' then jsonb_typeof(item) = 'boolean'
                else false
            end, false)
        )
        else false
    end;
$$;

revoke all on function public.snapocr_valid_edit_preferences(jsonb) from public, anon, authenticated;

create function public.snapocr_sync_edit_preferences(
    desired_enabled boolean default null,
    expected_revision bigint default null,
    new_snapshot jsonb default null
)
returns jsonb
language plpgsql security definer
set search_path = ''
as $$
declare
    owner_id uuid := auth.uid();
    account public.snapocr_account_edit_preferences%rowtype;
    legacy jsonb;
    conflict boolean := false;
begin
    if owner_id is null then
        raise exception 'Login required' using errcode = '42501';
    end if;

    if desired_enabled is null and new_snapshot is null then
        select * into account from public.snapocr_account_edit_preferences where user_id = owner_id;
    else
        if expected_revision is null or expected_revision < 0 or
            (new_snapshot is not null and (desired_enabled is not null or
             not public.snapocr_valid_edit_preferences(new_snapshot))) then
            raise exception 'Invalid preferences' using errcode = '22023';
        end if;

        insert into public.snapocr_account_edit_preferences (user_id) values (owner_id)
            on conflict (user_id) do nothing;
        select * into strict account from public.snapocr_account_edit_preferences
            where user_id = owner_id for update;

        if account.revision <> expected_revision or (new_snapshot is not null and not account.enabled) then
            conflict := true;
        elsif account.enabled is distinct from coalesce(desired_enabled, account.enabled) or new_snapshot is not null then
            if account.revision = 0 and desired_enabled then
                begin
                    select (raw_user_meta_data->>'snapocr_edit_preferences_v1')::jsonb into legacy
                        from auth.users where id = owner_id;
                    if legacy->>'model' = '' then
                        legacy := legacy - 'model';
                    end if;
                    if public.snapocr_valid_edit_preferences(legacy) then
                        account.snapshot := legacy;
                    end if;
                exception when invalid_text_representation then
                    null;
                end;
            end if;
            update public.snapocr_account_edit_preferences
                set enabled = coalesce(desired_enabled, account.enabled),
                    revision = account.revision + 1,
                    snapshot = coalesce(new_snapshot, account.snapshot)
                where user_id = owner_id returning * into account;
        end if;
    end if;

    return jsonb_build_object(
        'enabled', coalesce(account.enabled, false),
        'revision', coalesce(account.revision, 0),
        'snapshot', case when account.enabled then account.snapshot else '{}'::jsonb end,
        'conflict', conflict
    );
end;
$$;

revoke all on function public.snapocr_sync_edit_preferences(boolean, bigint, jsonb) from public, anon;
grant execute on function public.snapocr_sync_edit_preferences(boolean, bigint, jsonb) to authenticated;
