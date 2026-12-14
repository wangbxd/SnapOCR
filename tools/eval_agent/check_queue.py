"""Read-only deployment check. Do not load images, model credentials or user text."""
import os

import pg8000.native

from auto_tune import database_ssl_context, parse_db_url


def main():
    db = pg8000.native.Connection(**parse_db_url(os.environ["SUPABASE_DB_URL"]),
                                  ssl_context=database_ssl_context(), timeout=25)
    try:
        db.run("begin read only")
        db.run("""
            select id, scene_tag, original_text, target_text, engine_used, provider, model,
                   outcome, style_note, source_crop_path, result_crop_path, session_history
            from public.snapocr_eval_samples
            where status = 'pending_review' order by created_at, id limit 0
        """)
        db.run("""
            select scene_tag, count(*) from public.snapocr_eval_samples
            where status = 'pending_review' group by scene_tag
        """)
        db.run("select diff_json, tuned_scenes, sample_count from public.snapocr_agent_upgrade_logs limit 0")
        baseline = db.run("""
            select version, min_client_version from public.snapocr_agent_policies
            where rollout_stage in ('canary_invited', 'production')
              and jsonb_typeof(policy_json->'scenes') = 'object'
            order by published_at desc limit 1
        """)
        if not baseline:
            raise RuntimeError("No active policy baseline")
        if db.run("select count(*) from public.snapocr_agent_heads")[0][0] != 2:
            raise RuntimeError("Missing Agent heads")
        if db.run("select count(*) from public.snapocr_learning where threshold between 1 and 30")[0][0] != 10:
            raise RuntimeError("Missing learning settings")
        db.run("rollback")
        print("Queue, upgrade log and active policy verified (read-only).")
    finally:
        db.close()


if __name__ == "__main__":
    main()
