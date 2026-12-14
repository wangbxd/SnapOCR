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


try:
    setup()
    test()
    test_v074()
finally:
    db.close()
    owner.execute('drop database '+name+' with (force)')
    owner.close()
