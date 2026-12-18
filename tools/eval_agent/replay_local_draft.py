"""Explicit administrator replay of a failed first local-photo batch.

Keeps contribution states and learning counters unchanged. New proposals
remain drafts and replace the failed draft only after the offline gate passes.
"""
from __future__ import annotations

import argparse
import copy
import json
import os
from typing import Any

import pg8000.native

from auto_tune import (
    AUTO_DASHSCOPE_VISION,
    IncompleteVisualPairs,
    PendingSample,
    call_openai_compat_tune_local_params,
    call_visual_model,
    database_ssl_context,
    load_backend_ai_runtime,
    load_historical_context,
    next_policy_version,
    parse_db_url,
    photo_baseline,
    resolve_dashscope_vision_models,
    sanitize_local_params,
    sanitize_session_history,
)
from local_offline_eval import evaluate_local_params_gate


class ReplayError(RuntimeError):
    """A safe replay diagnostic that contains no sample data."""


def replay_local_draft(conn: Any, candidate: str, storage_url: str, storage_key: str,
                       dashscope_key: str) -> dict[str, Any]:
    if not storage_url or not storage_key:
        raise ReplayError("Replay requires SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY for all redacted images")

    conn.run("begin")
    try:
        if not conn.run("select pg_try_advisory_xact_lock(733054)")[0][0]:
            raise RuntimeError("Another local replay is running")
        completed = conn.run("""
            select status,candidate_version from public.snapocr_agent_upgrade_logs
            where trigger_source='manual_visual_replay' and diff_json->>'replay_of'=:candidate
            order by created_at desc limit 1
        """, candidate=candidate)
        if completed:
            conn.run("rollback")
            return {"status": completed[0][0], "candidate": completed[0][1], "already_replayed": True}

        # Older upgrade logs lack sample IDs. Recover only an unambiguous first batch.
        logs = conn.run("""
            select l.baseline_version,l.sample_count,l.created_at,h.revision
            from public.snapocr_agent_upgrade_logs l
            join public.snapocr_agent_heads h on h.agent='photo'
            where l.candidate_version=:candidate and l.status='published_draft'
              and l.tuned_scenes=array['photo_local']::text[]
              and h.draft=:candidate and h.live=l.baseline_version and h.trial is null
              and l.diff_json->'local_offline_gate'->>'gate_passed'='false'
              and not exists (
                select 1 from public.snapocr_agent_upgrade_logs older
                where older.created_at<l.created_at and older.sample_count>0
                  and 'photo_local'=any(older.tuned_scenes))
        """, candidate=candidate)
        if len(logs) != 1:
            raise ReplayError("Draft is not an unambiguous failed first local-photo batch")
        base_version, sample_count, created_at, revision = logs[0]
        if not 1 <= sample_count <= 5:
            raise ReplayError("Replay requires one to five complete image pairs")

        rows = conn.run("""
            select id::text,scene_tag,original_text,target_text,engine_used,provider,model,
              outcome,style_note,source_crop_path,coalesce(result_crop_path,''),
              coalesce(session_history,'[]'::jsonb)
            from public.snapocr_eval_samples
            where scene_tag='photo_local' and status='approved' and withdrawn_at is null
              and created_at<=:created_at order by created_at,id
        """, created_at=created_at)
        if len(rows) != sample_count or any(not row[9] or not row[10] for row in rows):
            raise ReplayError("Original batch membership or complete image references could not be verified")
        samples = [PendingSample(
            sample_id=r[0], scene_tag=r[1], original_text=r[2] or "", target_text=r[3] or "",
            engine_used=r[4] or "local", provider=r[5] or "", model=r[6] or "", outcome=r[7] or "success",
            style_note=r[8] or "", source_crop_path=r[9], result_crop_path=r[10],
            session_history=sanitize_session_history(r[11]),
        ) for r in rows]
        policy_rows = conn.run("""
            select min_client_version,policy_json from public.snapocr_agent_policies where version=:base
        """, base=base_version)
        if len(policy_rows) != 1:
            raise ReplayError("Baseline policy is unavailable")
        min_client_version, policy = policy_rows[0]
        if isinstance(policy, str):
            policy = json.loads(policy)
        baseline_scene = policy.get("scenes", {}).get("photo_local") or photo_baseline("photo_local")
        baseline_local = sanitize_local_params(baseline_scene.get("local_params"), None, scene_tag="photo_local")

        runtime = load_backend_ai_runtime(conn, dashscope_key, "https://dashscope.aliyuncs.com/compatible-mode/v1",
                                          AUTO_DASHSCOPE_VISION, "", "", "deepseek-chat")
        if not runtime["vlm_enabled"] or not runtime["vlm_api_key"]:
            raise ReplayError("DashScope visual backend is disabled or has no credential")
        model = runtime["vlm_model"]
        if model == AUTO_DASHSCOPE_VISION:
            model = resolve_dashscope_vision_models(runtime["vlm_base_url"], runtime["vlm_api_key"])
        evidence: dict[str, Any] = {}
        params, _ = call_visual_model(
            call_openai_compat_tune_local_params, model, scene_tag="photo_local", samples=samples,
            baseline_local=baseline_local, api_key=runtime["vlm_api_key"], base_url=runtime["vlm_base_url"],
            provider_label="dashscope", supabase_url=storage_url, service_role_key=storage_key,
            enable_vision=True, evidence=evidence, require_complete_pairs=True,
            historical_context=load_historical_context(conn, "photo", "photo_local"),
        )
        evidence.pop("_screened_sample_ids", None)
        used = evidence.get("sample_screening", {}).get("local", {}).get("used", 0)
        gate = evaluate_local_params_gate("photo_local", baseline_local, params)
        passed = bool(used and gate["gate_passed"] and params != baseline_local)

        # Recheck sample consent and the exact head before recording or replacing any draft.
        conn.run("select pg_advisory_xact_lock(733053)")
        locked = conn.run("""
            select id from public.snapocr_eval_samples
            where id=any(cast(:ids as uuid[])) and status='approved' and withdrawn_at is null
            order by id for update
        """, ids=[sample.sample_id for sample in samples])
        heads = conn.run("""
            select agent from public.snapocr_agent_heads where agent='photo' and live=:base
              and draft=:candidate and trial is null and revision=:revision for update
        """, base=base_version, candidate=candidate, revision=revision)
        if len(locked) != sample_count or not heads:
            raise RuntimeError("Sample authorization or policy head changed during replay")

        new_version = ""
        status = "replay_blocked"
        if passed:
            new_version = next_policy_version({r[0] for r in conn.run("select version from public.snapocr_agent_policies")})
            updated_policy = copy.deepcopy(policy)
            updated_scene = copy.deepcopy(baseline_scene)
            updated_scene["local_params"] = params
            updated_policy.setdefault("scenes", {})["photo_local"] = updated_scene
            conn.run("""
                insert into public.snapocr_agent_policies
                  (version,min_client_version,rollout_stage,policy_json,rollback_to,notes)
                values(:version,:min_client,'draft',cast(:policy as jsonb),:base,:notes)
            """, version=new_version, min_client=min_client_version, policy=json.dumps(updated_policy),
                base=base_version, notes=f"Visual replay of {candidate}; offline gate passed")
            conn.run("""
                update public.snapocr_agent_heads set draft=:version,revision=gen_random_uuid()
                where agent='photo' and draft=:candidate and revision=:revision
            """, version=new_version, candidate=candidate, revision=revision)
            status = "replay_published_draft"

        # No analysis.selected or sample_count increments: this is a replay of already-counted contributions.
        outcome = {
            "replay_of": candidate, "replayed_samples": sample_count,
            "replay_analysis": evidence, "local_offline_gate": {"gate_passed": gate["gate_passed"], "scenes": {"photo_local": gate}},
        }
        summary = (f"百炼图文复盘 {candidate}：{evidence.get('vlm_model')}，{sample_count} 条样本，"
                   f"{evidence.get('images',0)} 张脱敏图；"
                   + ("通过离线闸门并生成草稿" if passed else "保留原草稿，" +
                      ("未通过离线闸门" if not gate["gate_passed"] else "没有可用的新参数")))
        conn.run("""
            insert into public.snapocr_agent_upgrade_logs
              (trigger_source,baseline_version,candidate_version,rollout_stage,tuned_scenes,sample_count,summary,diff_json,status)
            values('manual_visual_replay',:base,:version,'draft',array['photo_local']::text[],0,:summary,cast(:diff as jsonb),:status)
        """, base=base_version, version=new_version, summary=summary, diff=json.dumps(outcome, ensure_ascii=False), status=status)
        conn.run("commit")
        return {"status": status, "candidate": new_version, "model": evidence.get("vlm_model"),
                "replayed": sample_count, "images": evidence.get("images"), "used": used,
                "gate_passed": gate["gate_passed"], "reasons": gate["reasons"]}
    except Exception:
        conn.run("rollback")
        raise


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--candidate", required=True)
    args = parser.parse_args()
    conn = pg8000.native.Connection(**parse_db_url(os.environ["SUPABASE_DB_URL"]), ssl_context=database_ssl_context())
    try:
        result = replay_local_draft(conn, args.candidate, os.environ.get("SUPABASE_URL", ""),
                                    os.environ.get("SUPABASE_SERVICE_ROLE_KEY", ""), os.environ.get("DASHSCOPE_API_KEY", ""))
        print(json.dumps(result, ensure_ascii=False))
    except (ReplayError, IncompleteVisualPairs) as exc:
        print("Replay failed:", str(exc))
        raise SystemExit(1) from None
    except Exception as exc:
        # Only print known diagnostic categories, never sample or provider response content.
        from auto_tune import visual_http_error
        print("Replay failed:", visual_http_error(exc))
        raise SystemExit(1) from None
    finally:
        conn.close()


if __name__ == "__main__":
    main()
