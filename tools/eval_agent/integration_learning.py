import os
from pathlib import Path
from unittest.mock import patch
import psycopg
import auto_tune

# Run only against a disposable PostgreSQL instance, never a Supabase project.
port = int(os.environ['TEST_PG_PORT'])
dsn = f'postgresql://postgres@127.0.0.1:{port}/postgres'
owner = psycopg.connect(dsn, autocommit=True, password=os.getenv('PGPASSWORD'))
name = 'snapocr_test_' + os.urandom(5).hex()
owner.execute('create database ' + name)
url = dsn[:-8] + name
db = psycopg.connect(url, autocommit=True)
run = db.execute
def one(sql, args=None):
    return run(sql,args).fetchone()[0]

def migration(pattern):
    return next(Path('supabase/migrations').glob(pattern)).read_text(encoding='utf-8')

def setup():
    for role in ['anon','authenticated']:
        if not one('select exists(select 1 from pg_roles where rolname=%s)',(role,)):
            run('create role '+role)
    run("""create schema auth;
        create table auth.users(id uuid primary key,phone text,email text);
        create function auth.uid() returns uuid language sql as
        $$ select current_setting('app.uid',true)::uuid $$;
        set app.uid='00000000-0000-0000-0000-000000000001';
        insert into auth.users(id) values(auth.uid());""")
    samples = migration('*v060_eval_samples.sql')
    run(samples[samples.index('-- 2.'):samples.index('create index if not exists snapocr_eval_samples_user')])
    run("alter table snapocr_eval_samples add column session_history jsonb default '[]'")
    run(migration('*v071_photo_eval_scenes.sql'))
    run(migration('*v060_agent_policies.sql'))
    admin = migration('*v060_admin_console*.sql')
    run(admin[:admin.index('-- 4.')])
    run(admin[admin.index('create or replace function public.snapocr_admin_overview'):admin.index('-- 8.')])
    run("create function snapocr_admin_set_policy_stage(text,text) returns void language sql as $$select$$")
    run(migration('*v073_learning.sql'))

def test():
    def update(subject, action, value, revision):
        run('select snapocr_admin_learning(%s,%s,%s,%s)',(subject,revision,action,value))
    def setting():
        return one("select revision from snapocr_learning where scene='document'")
    def state():
        return one("select state from snapocr_learning where scene='document'")
    def head(agent):
        return one("select revision from snapocr_agent_heads where agent=%s",(agent,))
    def sample(scene):
        return one("""insert into snapocr_eval_samples(id,user_id,scene_tag,source_crop_path,outcome)
                      values(gen_random_uuid(),auth.uid(),%s,'synthetic','wrong_text') returning id""",(scene,))
    rev=setting()
    try:
        update('document','threshold','1',rev)
        raise AssertionError('non-admin allowed')
    except psycopg.errors.InsufficientPrivilege:
        pass
    run('insert into snapocr_admins(user_id) values(auth.uid())')
    assert len(one('select snapocr_admin_overview()')['learning']) == 10
    for bad in ['0','31','-5','1.5']:
        try:
            update('document','threshold',bad,rev)
            raise AssertionError('invalid limit')
        except psycopg.errors.RaiseException:
            pass
    run('listen snapocr_ready')
    sample('document')
    assert state()=='waiting'
    update('document','threshold','1',rev)
    assert state()=='queued'
    assert next(db.notifies(timeout=2,stop_after=1)).channel=='snapocr_ready'
    try:
        update('document','threshold','5',rev)
        raise AssertionError('stale edit')
    except psycopg.errors.SerializationFailure:
        pass
    update('document','threshold','2',setting())
    assert state()=='waiting'
    ident=sample('document')
    assert state()=='queued'
    run("update snapocr_eval_samples set status='withdrawn' where id=%s",(ident,))
    assert state()=='waiting'
    sample('document')
    sample('photo_local')
    assert one("select count(*) from snapocr_learning where state='queued'")==1
    run("begin")
    assert one("select job_limit from snapocr_claim_learning(20)")==2
    assert not run("select * from snapocr_claim_learning(20)").fetchall()
    run("rollback")
    photo_rev=head('photo')
    with patch.object(auto_tune,'database_ssl_context',return_value=False):
        outcome=auto_tune.run_auto_tune(url)
        assert outcome['consumed_sample_count']==2
        assert not auto_tune.run_auto_tune(url)['triggered']
    version=outcome['candidate_version']
    assert version not in one("select snapocr_get_active_policy()")['version']
    try:
        one("select snapocr_trial_feedback('stale')")
        raise AssertionError('uninvited feedback')
    except psycopg.errors.InsufficientPrivilege:
        pass
    run('insert into snapocr_eval_invites(user_id) values(auth.uid())')
    update('text','trial',version,head('text'))
    assert version in one("select snapocr_get_active_policy()")['version']
    loaded=one("select snapocr_get_active_policy()")['version']
    for rating in (1,-1,0,1):
        assert one("select snapocr_trial_feedback(%s,'text',%s)",(loaded,rating))=={'text':rating}
    stats=next(h for h in one('select snapocr_admin_overview()')['heads'] if h['agent']=='text')
    assert stats['positive']==1 and stats['negative']==0
    assert len(stats['trend'])==7 and stats['trend'][-1]['total']==2
    update('text','promote',version,head('text'))
    assert one("select live from snapocr_agent_heads where agent='text'")==version
    update('text','rollback',outcome['baseline_version'],head('text'))
    assert head('photo')==photo_rev
    result=one('select snapocr_admin_overview()')
    doc=next(item for item in result['learning'] if item['scene']=='document')
    assert doc['processed']==2 and doc['pending']==0 and doc['threshold']==2
    # Trigger a photo draft, then canary, then discard. Text must remain unchanged.
    text_rev=head('text')
    photo='photo_remove'
    update(photo,'threshold','1',one("select revision from snapocr_learning where scene='photo_remove'"))
    sample(photo)
    with patch.object(auto_tune,'database_ssl_context',return_value=False):
        assert not auto_tune.run_auto_tune(url, daily_cap=1)['triggered']
        draft=auto_tune.run_auto_tune(url, target_stage='draft')['candidate_version']
    assert draft not in one("select snapocr_get_active_policy()")['version']
    update('photo','trial',draft,head('photo'))
    assert 'photo_remove' in one("select snapocr_get_active_policy()")['policy_json']['scenes']
    update('photo','discard',draft,head('photo'))
    assert head('text') == text_rev
    sample(photo)
    run("select * from snapocr_claim_learning(20)")
    run("update snapocr_learning set started_at=now()-interval '16 minutes' where scene='photo_remove'")
    assert not run("select * from snapocr_claim_learning(20)").fetchall()
    assert one("select state from snapocr_learning where scene='photo_remove'")=='review'
    update(photo,'resume','',one("select revision from snapocr_learning where scene='photo_remove'"))
    assert one("select state from snapocr_learning where scene='photo_remove'")=='queued'
    print('PostgreSQL learning tests passed')

def test_v074():
    import tempfile
    from PIL import Image
    import comparison
    from test_comparison import make_pack
    from psycopg.rows import dict_row

    run(migration("*v074_comparisons.sql"))
    run("set role authenticated")
    try:
        run("select * from snapocr_comparisons")
        raise AssertionError("private comparisons table leaked")
    except psycopg.errors.InsufficientPrivilege:
        pass
    run("reset role")

    def head():
        return run("select live,draft,revision from snapocr_agent_heads where agent='photo'").fetchone()

    def change(action, candidate):
        run("select snapocr_admin_learning('photo',%s,%s,%s)", (head()[2], action, candidate))

    def draft():
        with patch.object(auto_tune,'database_ssl_context',return_value=False):
            outcome = auto_tune.run_auto_tune(url)
        assert outcome["rollout_stage"] == "draft"
        return outcome["candidate_version"]

    def forbid(candidate):
        try:
            change("trial", candidate)
            raise AssertionError("candidate bypassed comparison")
        except psycopg.errors.RaiseException as error:
            assert "Approved paired comparison required" in str(error)

    def synthetic_pending():
        run("""insert into snapocr_eval_samples(id,user_id,scene_tag,source_crop_path,outcome)
               values(gen_random_uuid(),auth.uid(),'photo_remove','synthetic','wrong_text')""")

    with (tempfile.TemporaryDirectory() as temp, psycopg.connect(url, autocommit=True, row_factory=dict_row) as worker,
          patch.object(comparison, "PRICE_MICROCNY", 10)):
        folder = Path(temp)
        digest = make_pack(folder)
        run("""insert into snapocr_comparison_config
           values('photo',true,%s,'isolated-test',now()+interval '1 day',500,2000,10,%s,15)""", (digest, comparison.MODEL))
        text_revision = one("select revision from snapocr_agent_heads where agent='text'")

        for expected in ("review", "regression", "missing", "budget", "uncertain", "stopped"):
            candidate = draft()
            forbid(candidate)
            calls = []
            run("""update snapocr_comparison_config set enabled=true, ceiling_microcny=%s where agent='photo'""",
                (200 if expected == "budget" else 500,))

            def generate(timeout, prepared, sample, accepted):
                assert timeout == 15
                task = f"isolated-{sample}-{len(calls)}"
                accepted("request-test", task)
                assert one("select count(*) from snapocr_comparison_calls where provider_task_id=%s", (task,)) >= 1
                calls.append(prepared)
                if expected == "uncertain":
                    raise TimeoutError
                if expected == "stopped":
                    run("update snapocr_comparison_config set enabled=false where agent='photo'")
                if expected == "missing":
                    return None, {"image_count": 1}
                result = prepared[0]
                if expected == "regression" and len(calls) % 2 == 0:
                    result = Image.new("RGB", (comparison.SIDE, comparison.SIDE), "white")
                return comparison.png(result), {"image_count": 1}

            comparison.poll(worker, folder, generate, lambda *_: "NEW")
            report = one("select snapocr_admin_comparisons('photo')")[0]
            assert report["candidate"] == candidate and report["status"] == expected, report["status"]
            reserved = {"review": 240, "regression": 240, "missing": 120,
                        "budget": 0, "uncertain": 10, "stopped": 10}
            assert report["reserved_microcny"] == reserved[expected]
            assert sum(row["reserved_microcny"] for row in report["scenes"]) == report["reserved_microcny"]
            original_count = len(calls)
            comparison.poll(worker, folder, generate, lambda *_: "NEW")
            assert len(calls) == original_count
            if expected == "uncertain":
                assert one("""select count(*) from snapocr_comparison_calls
                              where batch=%s and provider_task_id is not null and acknowledged_at is null""",
                           (report["id"],)) == 1
                cfg = worker.execute("select * from snapocr_comparison_config where agent='photo'").fetchone()
                run("update snapocr_comparisons set status='running' where id=%s", (report["id"],))
                job = worker.execute("select * from snapocr_comparisons where id=%s", (report["id"],)).fetchone()
                _, fixtures = comparison.load_pack(folder / (digest + ".json"), "photo", digest)
                calls_before_resume = len(calls)
                resumed = []

                def recover(timeout, task):
                    assert timeout == 15 and task.startswith("isolated-")
                    resumed.append(task)
                    return comparison.png(calls[0][0]), {"image_count": 1}

                def continue_pair(timeout, prepared, sample, accepted):
                    calls.append(prepared)
                    accepted("resume-test", "resume-new-task")
                    return comparison.png(prepared[0]), {"image_count": 1}

                assert comparison.process(worker, cfg, job, {job["baseline"]: {}, job["candidate"]: {}},
                    fixtures[:1], continue_pair, lambda *_: "NEW", recover=recover, finish=False) == "review"
                assert len(resumed) == 1 and len(calls) == calls_before_resume + 1
                assert one("select count(*) from snapocr_comparison_calls where batch=%s", (report["id"],)) == 2
                run("update snapocr_comparisons set status='uncertain' where id=%s", (report["id"],))
            forbid(candidate)
            batch = report["id"]
            if expected == "review":
                old_uid = one("select auth.uid()")
                run("insert into auth.users(id) values('00000000-0000-0000-0000-000000000002')")
                run("set app.uid='00000000-0000-0000-0000-000000000002'")
                sample = report["cases"][0]["sample"]
                try:
                    one("select snapocr_admin_comparison_case(%s,%s)", (batch,sample))
                    raise AssertionError("non-admin read private image")
                except psycopg.errors.InsufficientPrivilege:
                    pass
                run("select set_config('app.uid',%s,false)", (str(old_uid),))
                for row in report["cases"]:
                    sample = row["sample"]
                    result = one("select snapocr_admin_comparison_case(%s,%s)", (batch,sample))
                    assert result["a_variant"] is None and result["source"] and result["reviewable"]
                    run("select snapocr_admin_comparison_rate(%s,%s,4,4,true)", (batch,sample))
                result = one("select snapocr_admin_comparison_case(%s,%s)", (batch,sample))
                assert result["a_variant"] in ("old","new") and result["old_metrics"] and not result["reviewable"]
                live = head()[0]
                change("trial", candidate)
                change("promote", candidate)
                change("rollback", live)
                assert head()[0] == live
            else:
                change("discard_draft", candidate)
            synthetic_pending()
            assert text_revision == one("select revision from snapocr_agent_heads where agent='text'")
        run("update snapocr_comparison_config set expires_at=now()-interval '1 minute'")
        run("select snapocr_comparison_cleanup()")
        assert one("select count(*) from snapocr_comparison_images") == 0
    print("PostgreSQL comparison tests passed")


def test_v075():
    run(migration("*v075_memory.sql"))
    admin_uid = "00000000-0000-0000-0000-000000000001"
    other_uid = "00000000-0000-0000-0000-000000000002"
    third_uid = "00000000-0000-0000-0000-000000000003"
    run("insert into auth.users(id) values(%s) on conflict do nothing", (third_uid,))

    # 1. Legacy samples MUST default to allow_memory_reuse = false.
    assert one("select count(*) from snapocr_eval_samples where allow_memory_reuse = true") == 0

    # 2. Insert opted-in sample for admin_uid and self_only sample for other_uid.
    s_shared = one("""insert into snapocr_eval_samples(id,user_id,scene_tag,source_crop_path,outcome,allow_memory_reuse)
                      values(gen_random_uuid(),%s,'photo_background','synthetic','success',true) returning id""", (admin_uid,))
    s_self = one("""insert into snapocr_eval_samples(id,user_id,scene_tag,source_crop_path,outcome,allow_memory_reuse)
                    values(gen_random_uuid(),%s,'photo_background','synthetic','success',true) returning id""", (other_uid,))
    s_del = one("""insert into snapocr_eval_samples(id,user_id,scene_tag,source_crop_path,outcome,allow_memory_reuse)
                   values(gen_random_uuid(),%s,'photo_remove','synthetic','success',true) returning id""", (third_uid,))

    # Uncertain attribution & pending memory.
    attr_id = one("""insert into snapocr_turn_attributions(sample_id,user_id,agent,scene,attribution,confidence,turn_count,summary,needs_review)
                     values(%s,%s,'photo','photo_background','uncertain',0.45,2,'混合纠错与新需求',true) returning id""", (s_shared, admin_uid))
    mem_shared = one("""insert into snapocr_case_memories(sample_id,owner_user_id,agent,scene,attribution,scope,status,title,trigger_keywords,lesson,avoid_pitfall)
                        values(%s,%s,'photo','photo_background','correction','shared_sanitized','pending_review','换背景保护标志',array['背景','标志'],'换背景时明确保护瓶身绿色标志与边缘高光。','避免误擦标志') returning id""", (s_shared, admin_uid))
    mem_self = one("""insert into snapocr_case_memories(sample_id,owner_user_id,agent,scene,attribution,scope,status,title,trigger_keywords,lesson,avoid_pitfall)
                      values(%s,%s,'photo','photo_background','correction','self_only','active','私有经验',array['背景'],'仅本人可见的构图经验。','') returning id""", (s_self, other_uid))
    run("""insert into snapocr_case_memories(sample_id,owner_user_id,agent,scene,attribution,scope,status,title,trigger_keywords,lesson,avoid_pitfall)
           values(%s,%s,'photo','photo_remove','correction','shared_sanitized','active','消除残影',array['消除'],'消除目标并补全背景纹理。','')""", (s_del, third_uid))

    # 3. Non-admin cannot access admin memory RPCs.
    run("select set_config('app.uid',%s,false)", (other_uid,))
    try:
        one("select snapocr_admin_memory_overview()")
        raise AssertionError("non-admin read memory overview")
    except psycopg.errors.InsufficientPrivilege:
        pass
    try:
        run("select snapocr_admin_memory_action('toggle_agent','photo','false')")
        raise AssertionError("non-admin toggled memory")
    except psycopg.errors.InsufficientPrivilege:
        pass

    # 4. Pending memory is not retrieved; self_only is visible to owner but NOT cross-account.
    res_other = one("select snapocr_retrieve_memories('photo','photo_background','把包装换背景保护标志',3)")
    assert len(res_other["items"]) == 1 and res_other["items"][0]["id"] == str(mem_self)
    assert "owner_user_id" not in res_other["items"][0] and "sample_id" not in res_other["items"][0]

    run("select set_config('app.uid',%s,false)", (admin_uid,))
    res_admin_before = one("select snapocr_retrieve_memories('photo','photo_background','把包装换背景保护标志',3)")
    assert res_admin_before["items"] == []  # mem_self NOT leaked cross-account; mem_shared still pending

    # 5. Admin resolves uncertain attribution and approves shared memory.
    overview = one("select snapocr_admin_memory_overview()")
    assert len(overview["uncertain_attributions"]) == 1
    run("select snapocr_admin_memory_action('resolve_attribution',%s,'correction')", (str(attr_id),))
    run("select snapocr_admin_memory_action('approve_memory',%s,'')", (str(mem_shared),))
    res_admin_after = one("select snapocr_retrieve_memories('photo','photo_background','把包装换背景保护标志',3)")
    assert len(res_admin_after["items"]) == 1 and res_admin_after["items"][0]["id"] == str(mem_shared)

    # 6. Admin kill-switch disables retrieval immediately & bumps cache_epoch.
    epoch_before = res_admin_after["cache_epoch"]
    run("select snapocr_admin_memory_action('toggle_agent','photo','false')")
    res_disabled = one("select snapocr_retrieve_memories('photo','photo_background','把包装换背景',3)")
    assert res_disabled["enabled"] is False and res_disabled["items"] == []
    assert res_disabled["cache_epoch"] > epoch_before
    run("select snapocr_admin_memory_action('toggle_agent','photo','true')")

    # 7. User revokes memory reuse -> immediate cleanup + cache_epoch bump + audit log.
    epoch_pre_revoke = one("select cache_epoch from snapocr_memory_config where agent='photo'")
    run("select snapocr_user_revoke_memory(%s)", (s_shared,))
    assert one("select count(*) from snapocr_case_memories where id=%s", (mem_shared,)) == 0
    assert one("select cache_epoch from snapocr_memory_config where agent='photo'") > epoch_pre_revoke
    assert one("select count(*) from snapocr_memory_cleanup_log where sample_id=%s and reason='reuse_revoked'", (s_shared,)) == 1

    # 8. Sample withdrawal cleans up memory immediately.
    run("update snapocr_eval_samples set status='withdrawn' where id=%s", (s_self,))
    assert one("select count(*) from snapocr_case_memories where id=%s", (mem_self,)) == 0
    assert one("select count(*) from snapocr_memory_cleanup_log where sample_id=%s and reason='sample_withdrawn'", (s_self,)) == 1

    # 9. Account deletion cascades and cleans up memory.
    run("delete from auth.users where id=%s", (third_uid,))
    assert one("select count(*) from snapocr_case_memories where owner_user_id=%s", (third_uid,)) == 0
    print("PostgreSQL V0.7.5 memory tests passed")


def test_v076():
    run(migration("*v076_hybrid_review.sql"))
    admin_uid = "00000000-0000-0000-0000-000000000001"
    other_uid = "00000000-0000-0000-0000-000000000002"
    run("select set_config('app.uid',%s,false)", (other_uid,))

    # 1. Non-admin blocked from hybrid overview & actions.
    try:
        one("select snapocr_admin_hybrid_overview()")
        raise AssertionError("non-admin read hybrid overview")
    except psycopg.errors.InsufficientPrivilege:
        pass

    run("select set_config('app.uid',%s,false)", (admin_uid,))
    overview = one("select snapocr_admin_hybrid_overview()")
    text_cfg = next(c for c in overview["configs"] if c["agent"] == "text")
    assert text_cfg["global_sample_threshold"] == 100

    # 2. Text Agent reaches 99 -> 100 triggers global review; Photo Agent stays untouched.
    run("update snapocr_hybrid_config set learned_since_global=99, total_learned_samples=99 where agent='text'")
    s100 = one("""insert into snapocr_eval_samples(id,user_id,scene_tag,source_crop_path,outcome,allow_memory_reuse)
                  values(gen_random_uuid(),%s,'document','synthetic','success',true) returning id""", (admin_uid,))
    res = one("select snapocr_credit_learned_samples('text', array[%s::uuid])", (s100,))
    assert res["credited"] == 1 and res["learned_since_global"] == 100 and res["global_run_id"] is not None
    assert one("select learned_since_global from snapocr_hybrid_config where agent='photo'") == 0

    # Re-crediting the same sample_id does NOT double count.
    dup = one("select snapocr_credit_learned_samples('text', array[%s::uuid])", (s100,))
    assert dup["credited"] == 0 and dup["learned_since_global"] == 100

    # 3. 4 new samples arrive DURING global review; completion preserves 4, failure does NOT reset.
    mid_ids = [
        one("""insert into snapocr_eval_samples(id,user_id,scene_tag,source_crop_path,outcome,allow_memory_reuse)
               values(gen_random_uuid(),%s,'document','synthetic','success',true) returning id""", (admin_uid,))
        for _ in range(4)
    ]
    mid_res = one("select snapocr_credit_learned_samples('text', %s::uuid[])", (mid_ids,))
    assert mid_res["credited"] == 4 and mid_res["learned_since_global"] == 104

    run("select snapocr_finish_review_run(%s::uuid, 'completed', '2026.12.9', '')", (res["global_run_id"],))
    assert one("select learned_since_global from snapocr_hybrid_config where agent='text'") == 4

    # Manual global review preview + trigger + failure preserves count.
    rev = one("select revision from snapocr_hybrid_config where agent='text'")
    preview = one("select snapocr_admin_hybrid_action('preview_manual_global','text',%s,'{}'::jsonb)", (rev,))
    assert preview["learned_since_global"] == 4 and preview["estimated_microcny"] > 0
    manual = one("select snapocr_admin_hybrid_action('trigger_manual_global','text',%s,'{}'::jsonb)", (rev,))
    run("select snapocr_finish_review_run(%s::uuid, 'failed', null, 'timeout')", (manual["run_id"],))
    assert one("select learned_since_global from snapocr_hybrid_config where agent='text'") == 4

    # 4. Special review deduplicates same-session retries, triggers once for 3 independent cases.
    for i in range(4):
        sid = one("""insert into snapocr_eval_samples(id,user_id,scene_tag,source_crop_path,outcome,allow_memory_reuse)
                     values(gen_random_uuid(),%s,'photo_background','synthetic','style_mismatch',true) returning id""", (admin_uid,))
        run("""insert into snapocr_failure_memories(sample_id,owner_user_id,agent,scene,session_key,failure_type,attribution,title,failure_summary,guard_rule)
               values(%s,%s,'photo','photo_background','same-session','mis_edit','correction','误删标志','同会话重试','保护绿色标志')""", (sid, admin_uid))
    assert one("select snapocr_check_special_review('photo','photo_background','mis_edit')") is None

    for i in range(2):
        sid = one("""insert into snapocr_eval_samples(id,user_id,scene_tag,source_crop_path,outcome,allow_memory_reuse)
                     values(gen_random_uuid(),%s,'photo_background','synthetic','style_mismatch',true) returning id""", (admin_uid,))
        run("""insert into snapocr_failure_memories(sample_id,owner_user_id,agent,scene,session_key,failure_type,attribution,title,failure_summary,guard_rule)
               values(%s,%s,'photo','photo_background',%s,'mis_edit','correction','误删标志','独立案例','保护绿色标志')""", (sid, admin_uid, f'indep-{i}'))
    sp_run_1 = one("select snapocr_check_special_review('photo','photo_background','mis_edit')")
    sp_run_2 = one("select snapocr_check_special_review('photo','photo_background','mis_edit')")
    assert sp_run_1 is not None and sp_run_1 == sp_run_2

    # 5. Withdrawing a source sample invalidates the affected core summary.
    run("""insert into snapocr_core_summaries(agent,version,status,baseline_policy,summary_text,protection_rules,source_sample_ids)
           values('text',1,'active','2026.12.1','保护文档排版','["保护原行距"]'::jsonb,array[%s::uuid])""", (s100,))
    run("update snapocr_eval_samples set status='withdrawn' where id=%s", (s100,))
    assert one("select status from snapocr_core_summaries where agent='text' and version=1") == "invalidated"
    assert one("select needs_regeneration from snapocr_core_summaries where agent='text' and version=1") is True
    print("PostgreSQL V0.7.6 hybrid learning tests passed")


def test_v077():
    run(migration("*v077_admin_ai_config.sql"))
    admin_uid = "00000000-0000-0000-0000-000000000001"
    other_uid = "00000000-0000-0000-0000-000000000002"

    # 1. Non-admin cannot read or modify backend AI config.
    run("select set_config('app.uid',%s,false)", (other_uid,))
    try:
        one("select snapocr_admin_backend_ai_config()")
        raise AssertionError("non-admin read backend ai config")
    except psycopg.errors.InsufficientPrivilege:
        pass

    # 2. Admin reads defaults and updates model routing with optimistic lock.
    run("select set_config('app.uid',%s,false)", (admin_uid,))
    cfg = one("select snapocr_admin_backend_ai_config()")
    assert cfg["vlm_model"] == "qwen-vl-max" and cfg["text_model"] == "deepseek-chat"
    assert "vlm_api_key" not in cfg and "text_api_key" not in cfg

    upd = one(
        "select snapocr_admin_update_backend_ai_config(%s::uuid, %s::jsonb)",
        (cfg["revision"], '{"vlm_model":"qwen2.5-vl-72b-instruct","text_model":"deepseek-reasoner","max_visual_pairs":4}'),
    )
    assert upd["revision"] != cfg["revision"]

    # Stale revision rejected.
    try:
        one("select snapocr_admin_update_backend_ai_config(%s::uuid, %s::jsonb)", (cfg["revision"], '{"vlm_model":"qwen-vl-max"}'))
        raise AssertionError("stale revision allowed")
    except psycopg.errors.SerializationFailure:
        pass

    # Insecure HTTP base_url rejected by CHECK constraint.
    try:
        one("select snapocr_admin_update_backend_ai_config(%s::uuid, %s::jsonb)", (upd["revision"], '{"vlm_base_url":"http://evil.example/v1"}'))
        raise AssertionError("http base_url allowed")
    except psycopg.errors.CheckViolation:
        pass

    # Runtime resolver returns updated models without leaking keys to client RPC.
    rt = one("select snapocr_resolve_backend_ai_runtime()")
    assert rt["vlm_model"] == "qwen2.5-vl-72b-instruct" and rt["text_model"] == "deepseek-reasoner" and rt["max_visual_pairs"] == 4
    print("PostgreSQL V0.7.7 admin AI config tests passed")


def test_v078():
    run(migration("*v078_admin_comparison_config.sql"))
    admin_uid = "00000000-0000-0000-0000-000000000001"
    other_uid = "00000000-0000-0000-0000-000000000002"

    # Non-admin blocked.
    run("select set_config('app.uid',%s,false)", (other_uid,))
    try:
        one("select snapocr_admin_comparison_configs()")
        raise AssertionError("non-admin read comparison configs")
    except psycopg.errors.InsufficientPrivilege:
        pass

    run("select set_config('app.uid',%s,false)", (admin_uid,))
    # Save CNY budget while keeping switch OFF (placeholder SHA allowed when disabled).
    run("delete from snapocr_comparison_config where agent='text'")
    cfgs = one("select snapocr_admin_comparison_configs()")
    t_cfg = next(c for c in cfgs if c["agent"] == "text")
    assert t_cfg["enabled"] is False and t_cfg["ceiling_microcny"] == 18_000_000

    res_off = one("select snapocr_admin_upsert_comparison_config('text', false, 20, 50, 0.50, 30, '', null, 300)")
    assert res_off["enabled"] is False and res_off["ceiling_microcny"] == 20_000_000 and res_off["total_microcny"] == 50_000_000

    # Turning ON without valid 64-hex SHA MUST fail.
    try:
        one("select snapocr_admin_upsert_comparison_config('text', true, 20, 50, 0.50, 30, '', null, 300)")
        raise AssertionError("enabled without manifest_sha")
    except psycopg.errors.RaiseException:
        pass

    # Turning ON with valid 64-hex SHA succeeds and converts CNY -> microcny.
    valid_sha = "a" * 64
    res_on = one("select snapocr_admin_upsert_comparison_config('text', true, 18, 36, 0.50, 45, %s, 'mobile-test', 300)", (valid_sha,))
    assert res_on["enabled"] is True and res_on["ceiling_microcny"] == 18_000_000 and res_on["total_microcny"] == 36_000_000
    print("PostgreSQL V0.7.8 admin comparison config tests passed")


def test_v082():
    run(migration("*v082_photo_local_queue.sql"))
    admin_uid = "00000000-0000-0000-0000-000000000001"
    run("select set_config('app.uid',%s,false)", (admin_uid,))

    # 1. Verify 11 learning slots including photo_local under photo agent.
    assert one("select count(*) from snapocr_learning") == 11
    assert one("select agent from snapocr_learning where scene='photo_local'") == "photo"
    overview = one("select snapocr_admin_overview()")
    assert len(overview["learning"]) == 11
    assert any(item["scene"] == "photo_local" and item["agent"] == "photo" for item in overview["learning"])

    # 2. Enqueue a photo_local sample, run auto_tune, verify local_offline_gate persisted & sample approved.
    run("update snapocr_agent_heads set draft=null, trial=null where agent='photo'")
    run("update snapocr_eval_samples set status='approved' where status='pending_review'")
    run("update snapocr_learning set state='waiting', queued_at=null, token=null where state in ('queued','running','review')")
    rev = one("select revision from snapocr_learning where scene='photo_local'")
    run("select snapocr_admin_learning('photo_local', %s, 'threshold', '1')", (rev,))
    sid = one("""
        insert into snapocr_eval_samples(id, user_id, scene_tag, engine_used, source_crop_path, outcome, style_note)
        values(gen_random_uuid(), %s, 'photo_local', 'local', 'synthetic', 'style_mismatch', '斜纹消除后有拉丝残影')
        returning id
    """, (admin_uid,))
    assert one("select state from snapocr_learning where scene='photo_local'") == "queued"

    with patch.object(auto_tune, "database_ssl_context", return_value=False):
        outcome = auto_tune.run_auto_tune(url)
    assert outcome["triggered"] is True
    assert outcome["tuned_scenes"] == ["photo_local"]
    assert outcome["consumed_sample_count"] == 1
    assert "local_offline_gate" in outcome and outcome["local_offline_gate"]["gate_passed"] is True
    assert one("select status from snapocr_eval_samples where id=%s", (sid,)) == "approved"
    gate_logged = one("""
        select diff_json->'local_offline_gate'->>'gate_passed'
        from snapocr_agent_upgrade_logs
        where candidate_version = %s
        order by created_at desc limit 1
    """, (outcome["candidate_version"],))
    assert gate_logged == "true"
    print("PostgreSQL V0.8.2 photo_local queue & local offline gate tests passed")


def test_v083():
    run(migration("*v083_ocr_post_scene.sql"))
    admin_uid = "00000000-0000-0000-0000-000000000001"
    run("select set_config('app.uid',%s,false)", (admin_uid,))

    # 1. Verify 12 learning slots including ocr_post under text agent.
    assert one("select count(*) from snapocr_learning") == 12
    assert one("select agent from snapocr_learning where scene='ocr_post'") == "text"
    overview = one("select snapocr_admin_overview()")
    assert len(overview["learning"]) == 12
    assert any(item["scene"] == "ocr_post" and item["agent"] == "text" for item in overview["learning"])

    # 2. Enqueue an ocr_post sample, run auto_tune, verify ocr_params & ocr_offline_gate persisted.
    run("update snapocr_agent_heads set draft=null, trial=null where agent='text'")
    run("update snapocr_eval_samples set status='approved' where status='pending_review'")
    run("update snapocr_learning set state='waiting', queued_at=null, token=null where state in ('queued','running','review')")
    rev = one("select revision from snapocr_learning where scene='ocr_post'")
    run("select snapocr_admin_learning('ocr_post', %s, 'threshold', '1')", (rev,))
    sid = one("""
        insert into snapocr_eval_samples(id, user_id, scene_tag, engine_used, source_crop_path, outcome, style_note)
        values(gen_random_uuid(), %s, 'ocr_post', 'local', 'synthetic', 'wrong_text', '误删正常字')
        returning id
    """, (admin_uid,))
    assert one("select state from snapocr_learning where scene='ocr_post'") == "queued"

    with patch.object(auto_tune, "database_ssl_context", return_value=False):
        outcome = auto_tune.run_auto_tune(url)
    assert outcome["triggered"] is True
    assert outcome["tuned_scenes"] == ["ocr_post"]
    assert "ocr_offline_gate" in outcome and outcome["ocr_offline_gate"]["gate_passed"] is True
    assert one("select status from snapocr_eval_samples where id=%s", (sid,)) == "approved"

    # 3. Promote text draft directly to live (bypassing comparison in test) & verify snapocr_get_active_policy forwards ocr_params.
    cand = outcome["candidate_version"]
    run("update snapocr_agent_policies set rollout_stage='production' where version=%s", (cand,))
    run("update snapocr_agent_heads set live=%s, draft=null where agent='text'", (cand,))
    active = one("select snapocr_get_active_policy('1.7.3', 'ios')")
    ocr_p = active["policy_json"].get("ocr_params")
    assert isinstance(ocr_p, dict) and ocr_p["trailing_gap_ratio"] > 1.15
    print("PostgreSQL V0.8.3 ocr_post queue & active ocr_params forwarding tests passed")


def test_v084():
    import pg8000.native
    import check_queue

    run(migration("*v084_doc_scan_scene.sql"))
    admin_uid = "00000000-0000-0000-0000-000000000001"
    run("select set_config('app.uid',%s,false)", (admin_uid,))

    # 1. Verify 13 learning slots including doc_scan under photo agent.
    assert one("select count(*) from snapocr_learning") == 13
    assert one("select agent from snapocr_learning where scene='doc_scan'") == "photo"
    overview = one("select snapocr_admin_overview()")
    assert len(overview["learning"]) == 13
    assert any(item["scene"] == "doc_scan" and item["agent"] == "photo" for item in overview["learning"])

    # 2. Verify check_queue.run_check (13 scenes + health report) succeeds on PG16.
    pg_conn = pg8000.native.Connection(**auto_tune.parse_db_url(url))
    try:
        chk = check_queue.run_check(pg_conn, health_report=True)
        assert chk["verified"] is True and chk["learning_count"] == 13
        assert "doc_scan" in chk["markdown"] and "ocr_post" in chk["markdown"]
    finally:
        pg_conn.close()

    # 3. Enqueue a doc_scan sample, run auto_tune, verify doc_params persisted & forwarded in active policy.
    run("update snapocr_agent_heads set draft=null, trial=null where agent='photo'")
    run("update snapocr_eval_samples set status='approved' where status='pending_review'")
    run("update snapocr_learning set state='waiting', queued_at=null, token=null where state in ('queued','running','review')")
    rev = one("select revision from snapocr_learning where scene='doc_scan'")
    run("select snapocr_admin_learning('doc_scan', %s, 'threshold', '1')", (rev,))
    sid = one("""
        insert into snapocr_eval_samples(id, user_id, scene_tag, engine_used, source_crop_path, outcome, style_note)
        values(gen_random_uuid(), %s, 'doc_scan', 'local', 'synthetic', 'style_mismatch', '增强发灰，清晰度误报')
        returning id
    """, (admin_uid,))
    assert one("select state from snapocr_learning where scene='doc_scan'") == "queued"

    with patch.object(auto_tune, "database_ssl_context", return_value=False):
        outcome = auto_tune.run_auto_tune(url)
    assert outcome["triggered"] is True
    assert outcome["tuned_scenes"] == ["doc_scan"]
    assert one("select status from snapocr_eval_samples where id=%s", (sid,)) == "approved"

    cand = outcome["candidate_version"]
    run("update snapocr_agent_policies set rollout_stage='production' where version=%s", (cand,))
    run("update snapocr_agent_heads set live=%s, draft=null where agent='photo'", (cand,))
    active = one("select snapocr_get_active_policy('1.7.4', 'ios')")
    doc_p = active["policy_json"].get("doc_params")
    ocr_p = active["policy_json"].get("ocr_params")
    assert isinstance(doc_p, dict) and doc_p["enhance_ev"] > 0.22 and doc_p["blur_laplacian_threshold"] < 65.0
    assert isinstance(ocr_p, dict)
    print("PostgreSQL V0.8.4 doc_scan queue & active doc_params forwarding tests passed")


def test_v087():
    import comparison
    import check_queue
    from psycopg.rows import dict_row

    run(migration("*v087_automatic_comparison.sql"))
    run("set app.uid='00000000-0000-0000-0000-000000000001'")
    run("delete from snapocr_comparison_config where agent='photo'")
    one("select snapocr_admin_upsert_comparison_config('photo', true, 12, 24)")
    automatic, enabled, digest = run(
        "select automatic_fixture,enabled,manifest_sha from snapocr_comparison_config where agent='photo'"
    ).fetchone()
    assert automatic and enabled and digest == comparison.UNASSIGNED_MANIFEST

    run("""insert into snapocr_agent_policies(version,min_client_version,rollout_stage,policy_json,rollback_to)
        select '2099.01.1',p.min_client_version,'draft',
          jsonb_set(p.policy_json,'{scenes}',coalesce(p.policy_json->'scenes','{}'::jsonb) ||
            jsonb_build_object('photo_remove',coalesce(p.policy_json->'scenes'->'photo_remove','{}'::jsonb) ||
              '{"prompt_template":"Preserve the adjacent label."}'::jsonb)),p.version
        from snapocr_agent_heads h join snapocr_agent_policies p on p.version=h.live where h.agent='photo'""")
    run("update snapocr_agent_heads set draft='2099.01.1',trial=null where agent='photo'")
    import pg8000.native
    with pg8000.native.Connection(**auto_tune.parse_db_url(url), ssl_context=False) as queue:
        assert "photo" in check_queue.check_comparison_ready(queue)["agents"]

    calls = []

    def generate(timeout, prepared, sample, accepted):
        calls.append(sample)
        return comparison.png(prepared[0]), {"image_count": 1}

    with psycopg.connect(url, autocommit=True, row_factory=dict_row) as worker:
        comparison.poll(worker, None, generate)
        assert len(calls) == 24
        comparison.poll(worker, None, generate)
        assert len(calls) == 24
        cfg = worker.execute("select * from snapocr_comparison_config where agent='photo'").fetchone()
        assert cfg["manifest_sha"] != comparison.UNASSIGNED_MANIFEST
        assert comparison.prepare_comparison_pack(None, cfg)[0] == cfg["manifest_sha"]

        report = one("select snapocr_admin_comparisons('photo')")[0]
        assert report["status"] == "review"
        for item in report["cases"]:
            run("select snapocr_admin_comparison_rate(%s,%s,4,4,true)", (report["id"], item["sample"]))
        rev = one("select revision from snapocr_agent_heads where agent='photo'")
        run("select snapocr_admin_learning('photo',%s,'trial','2099.01.1')", (rev,))
        assert one("select trial from snapocr_agent_heads where agent='photo'") == "2099.01.1"

        run("""insert into snapocr_agent_policies(version,min_client_version,rollout_stage,policy_json,rollback_to)
            select '2099.01.2',p.min_client_version,'draft',
              jsonb_set(p.policy_json,'{doc_params}','{"enhance_ev":0.34}'),p.version
            from snapocr_agent_heads h join snapocr_agent_policies p on p.version=h.live where h.agent='photo'""")
        run("update snapocr_agent_heads set draft='2099.01.2',trial=null where agent='photo'")
        comparison.poll(worker, None, generate)
        assert len(calls) == 24
        rev = one("select revision from snapocr_agent_heads where agent='photo'")
        try:
            run("select snapocr_admin_learning('photo',%s,'trial','2099.01.2')", (rev,))
            raise AssertionError("local draft admitted as a cloud comparison")
        except psycopg.errors.RaiseException as error:
            assert "On-device comparison required" in str(error)
    print("PostgreSQL V0.8.7 automatic fixture and comparison routing tests passed")


try:
    setup()
    test()
    test_v074()
    test_v075()
    test_v076()
    test_v077()
    test_v078()
    test_v082()
    test_v083()
    test_v084()
    test_v087()
except Exception as exc:
    import traceback
    tb = traceback.format_exc()
    print(tb)
    print(f"::error::{type(exc).__name__}: {exc}")
    raise
finally:
    db.close()
    owner.execute('drop database '+name+' with (force)')
    owner.close()
