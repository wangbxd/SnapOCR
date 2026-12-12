-- V0.6.1: Add desensitized text-only session_history to eval samples for VLM/LLM multi-turn root-cause analysis

alter table public.snapocr_eval_samples
    add column if not exists session_history jsonb not null default '[]'::jsonb;

alter table public.snapocr_eval_samples
    drop constraint if exists snapocr_eval_samples_session_history_check;

alter table public.snapocr_eval_samples
    add constraint snapocr_eval_samples_session_history_check
    check (
        jsonb_typeof(session_history) = 'array'
        and octet_length(session_history::text) <= 16384
        and session_history::text !~* 'https?://'
        and session_history::text !~* 'sk-[A-Za-z0-9_-]{8,}'
    );

-- Ensure withdrawing a sample also scrubs session_history
create or replace function public.snapocr_withdraw_eval_sample(p_sample_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    owner_id uuid := auth.uid();
    target_row public.snapocr_eval_samples%rowtype;
    deleted_files integer := 0;
begin
    if owner_id is null then
        raise exception 'Login required' using errcode = '42501';
    end if;

    select * into target_row
    from public.snapocr_eval_samples
    where id = p_sample_id
      and user_id = owner_id
    for update;

    if not found then
        raise exception 'Sample not found' using errcode = 'P0002';
    end if;

    delete from storage.objects
    where bucket_id = 'eval-samples'
      and name in (target_row.source_crop_path, coalesce(target_row.result_crop_path, ''));
    get diagnostics deleted_files = row_count;

    update public.snapocr_eval_samples
    set status = 'withdrawn',
        withdrawn_at = coalesce(withdrawn_at, now()),
        original_text = '',
        target_text = '',
        style_note = '',
        session_history = '[]'::jsonb,
        source_crop_path = '',
        result_crop_path = null
    where id = p_sample_id
      and user_id = owner_id;

    return jsonb_build_object(
        'sample_id', p_sample_id,
        'status', 'withdrawn',
        'deleted_files', deleted_files
    );
end;
$$;

revoke all on function public.snapocr_withdraw_eval_sample(uuid) from public, anon;
grant execute on function public.snapocr_withdraw_eval_sample(uuid) to authenticated;
