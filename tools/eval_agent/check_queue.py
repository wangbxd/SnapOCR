"""Read-only deployment check & Agent queue health report.

Do not load images, model credentials or user text.
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import os
from typing import Any

import pg8000.native

from auto_tune import database_ssl_context, parse_db_url

EXPECTED_LEARNING_SCENES = 13
STALE_DRAFT_DAYS = 7


def _extract_analysis_paths(diff_json: Any) -> list[str]:
    if isinstance(diff_json, str):
        try:
            diff_json = json.loads(diff_json)
        except Exception:
            return []
    if not isinstance(diff_json, dict):
        return []
    analysis = diff_json.get("analysis")
    if not isinstance(analysis, dict):
        return []
    paths: list[str] = []
    for entry in analysis.values():
        if isinstance(entry, dict) and entry.get("path"):
            paths.append(str(entry["path"]).strip().lower())
    return paths


def evaluate_health_alerts(
    slots: list[dict[str, Any]],
    recent_logs: list[dict[str, Any]],
    stale_drafts: list[dict[str, Any]],
    stale_draft_days: int = STALE_DRAFT_DAYS,
) -> dict[str, Any]:
    """Inspect queue slots, recent tuning logs, and aging drafts to surface actionable alerts."""
    alerts: list[dict[str, Any]] = []
    critical = False

    # 1. Scene stuck in 'review' or repeated failures >= 2
    for slot in slots:
        scene = str(slot.get("scene", ""))
        state = str(slot.get("state", ""))
        failures = int(slot.get("failures", 0) or 0)
        if state == "review":
            critical = True
            alerts.append({
                "severity": "critical",
                "code": "scene_in_review",
                "scene": scene,
                "message": f"场景 `{scene}` 处于 `review` 暂停状态（累计失败 {failures} 次），需管理员在学习中心排查并点击「恢复」。",
            })
        elif failures >= 2:
            alerts.append({
                "severity": "warning",
                "code": "repeated_failures",
                "scene": scene,
                "message": f"场景 `{scene}` 累计失败 {failures} 次（当前状态 `{state}`），建议核查近期任务日志。",
            })

    # 2. Most recent 3 tuning logs all degraded to 'rules'
    tuning_logs = [log for log in recent_logs if _extract_analysis_paths(log.get("diff_json"))]
    if len(tuning_logs) >= 3:
        last_three = tuning_logs[:3]
        all_rules = True
        for log in last_three:
            paths = _extract_analysis_paths(log.get("diff_json"))
            if not paths or any(p != "rules" for p in paths):
                all_rules = False
                break
        if all_rules:
            alerts.append({
                "severity": "warning",
                "code": "repeated_rules_fallback",
                "scene": "*",
                "message": "最近 3 次自动调优全部退化为 `rules` 规则引擎（疑似百炼/DeepSeek 密钥失效、欠费或接口异常）。",
            })

    # 3. Active draft sitting unprocessed for > stale_draft_days
    for draft in stale_drafts:
        age_days = float(draft.get("age_days", 0.0) or 0.0)
        if age_days >= stale_draft_days:
            alerts.append({
                "severity": "warning",
                "code": "stale_draft",
                "scene": str(draft.get("agent", "")),
                "message": (
                    f"`{draft.get('agent', '?')}` Agent 草稿 `{draft.get('version', '?')}` "
                    f"已积压 {age_days:.1f} 天未处理（超过 {stale_draft_days} 天阈值）。"
                ),
            })

    return {
        "healthy": len(alerts) == 0,
        "critical": critical,
        "alerts": alerts,
    }


def format_health_report_markdown(
    slots: list[dict[str, Any]],
    evaluation: dict[str, Any],
    stale_drafts: list[dict[str, Any]] | None = None,
) -> str:
    """Render a concise Markdown summary suitable for $GITHUB_STEP_SUMMARY."""
    lines: list[str] = ["## SnapOCR Agent 队列健康报告", ""]
    if evaluation["healthy"]:
        lines.append(f"> 🟢 所有 {len(slots)} 个学习场景队列健康，无卡死、连续降级或积压草稿。")
    else:
        badge = "🔴 发现严重卡死告警" if evaluation["critical"] else "🟡 发现健康告警"
        lines.append(f"> {badge}（共 {len(evaluation['alerts'])} 项）")
        lines.append("")
        for alert in evaluation["alerts"]:
            icon = "🚨" if alert["severity"] == "critical" else "⚠️"
            lines.append(f"- {icon} **[{alert['code']}]** {alert['message']}")
    lines.append("")
    lines.append("| Agent | 场景 | 状态 | 待处理 / 门槛 | 失败次数 |")
    lines.append("| --- | --- | --- | --- | --- |")
    for slot in sorted(slots, key=lambda x: (str(x.get("agent", "")), str(x.get("scene", "")))):
        state = str(slot.get("state", "waiting"))
        state_icon = {"waiting": "⏳", "queued": "📬", "running": "⚙️", "review": "🚨"}.get(state, "•")
        pending = int(slot.get("pending", 0) or 0)
        threshold = int(slot.get("threshold", 5) or 5)
        failures = int(slot.get("failures", 0) or 0)
        lines.append(
            f"| `{slot.get('agent', '')}` | `{slot.get('scene', '')}` | {state_icon} `{state}` | {pending} / {threshold} | {failures} |"
        )
    if stale_drafts:
        lines.append("")
        lines.append("### 当前活跃草稿")
        for d in stale_drafts:
            lines.append(f"- `{d.get('agent')}`: `{d.get('version')}`（已存在 {float(d.get('age_days', 0.0)):.1f} 天）")
    lines.append("")
    return "\n".join(lines)


def collect_health_snapshot(db: Any) -> tuple[list[dict[str, Any]], list[dict[str, Any]], list[dict[str, Any]]]:
    """Read-only snapshot of learning slots, recent tuning logs, and active drafts."""
    pending_rows = db.run("""
        select scene_tag, count(*) from public.snapocr_eval_samples
        where status = 'pending_review' group by scene_tag
    """)
    pending_map = {str(r[0]): int(r[1]) for r in pending_rows}

    slot_rows = db.run("""
        select scene, agent, state, threshold, failures
        from public.snapocr_learning
        order by agent, scene
    """)
    slots = [
        {
            "scene": str(r[0]),
            "agent": str(r[1]),
            "state": str(r[2]),
            "threshold": int(r[3]),
            "failures": int(r[4]),
            "pending": pending_map.get(str(r[0]), 0),
        }
        for r in slot_rows
    ]

    log_rows = db.run("""
        select candidate_version, diff_json, created_at
        from public.snapocr_agent_upgrade_logs
        where diff_json ? 'analysis'
        order by created_at desc
        limit 5
    """)
    recent_logs = [
        {"candidate_version": str(r[0] or ""), "diff_json": r[1], "created_at": str(r[2] or "")}
        for r in log_rows
    ]

    draft_rows = db.run("""
        select h.agent, h.draft, p.published_at
        from public.snapocr_agent_heads h
        join public.snapocr_agent_policies p on p.version = h.draft
        where h.draft is not null
    """)
    now_utc = dt.datetime.now(dt.timezone.utc)
    stale_drafts: list[dict[str, Any]] = []
    for r in draft_rows:
        pub = r[2]
        if isinstance(pub, dt.datetime):
            if pub.tzinfo is None:
                pub = pub.replace(tzinfo=dt.timezone.utc)
            age_days = max(0.0, (now_utc - pub).total_seconds() / 86400.0)
        else:
            age_days = 0.0
        stale_drafts.append({"agent": str(r[0]), "version": str(r[1]), "age_days": round(age_days, 2)})

    return slots, recent_logs, stale_drafts


def run_check(db: Any, health_report: bool = False, summary_path: str = "") -> dict[str, Any]:
    db.run("begin read only")
    try:
        db.run("""
            select id, scene_tag, original_text, target_text, engine_used, provider, model,
                   outcome, style_note, source_crop_path, result_crop_path, session_history
            from public.snapocr_eval_samples
            where status = 'pending_review' order by created_at, id limit 0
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
        learning_count = db.run(
            "select count(*) from public.snapocr_learning where threshold between 1 and 30"
        )[0][0]
        if learning_count != EXPECTED_LEARNING_SCENES:
            raise RuntimeError(
                f"Expected {EXPECTED_LEARNING_SCENES} learning settings (including photo_local), got {learning_count}"
            )
        photo_local_exists = db.run(
            "select exists(select 1 from public.snapocr_learning where scene = 'photo_local' and agent = 'photo')"
        )[0][0]
        if not photo_local_exists:
            raise RuntimeError("Missing photo_local learning slot in snapocr_learning")
        ocr_post_exists = db.run(
            "select exists(select 1 from public.snapocr_learning where scene = 'ocr_post' and agent = 'text')"
        )[0][0]
        if not ocr_post_exists:
            raise RuntimeError("Missing ocr_post learning slot in snapocr_learning")
        doc_scan_exists = db.run(
            "select exists(select 1 from public.snapocr_learning where scene = 'doc_scan' and agent = 'photo')"
        )[0][0]
        if not doc_scan_exists:
            raise RuntimeError("Missing doc_scan learning slot in snapocr_learning")

        result: dict[str, Any] = {"verified": True, "learning_count": learning_count}
        if health_report:
            slots, recent_logs, stale_drafts = collect_health_snapshot(db)
            evaluation = evaluate_health_alerts(slots, recent_logs, stale_drafts)
            md = format_health_report_markdown(slots, evaluation, stale_drafts)
            result["health"] = evaluation
            result["markdown"] = md
            target_summary = summary_path or os.getenv("GITHUB_STEP_SUMMARY", "").strip()
            if target_summary:
                with open(target_summary, "a", encoding="utf-8") as fh:
                    fh.write(md + "\n")
            if not evaluation["healthy"]:
                for alert in evaluation["alerts"]:
                    prefix = "::warning::" if os.getenv("GITHUB_ACTIONS") == "true" else "WARNING: "
                    print(f"{prefix}[{alert['code']}] {alert['message']}", flush=True)
        return result
    finally:
        db.run("rollback")


def check_comparison_ready(db: Any) -> dict[str, Any]:
    """Read-only check whether any agent has paid comparison enabled, active draft, and budget left."""
    db.run("begin read only")
    try:
        rows = db.run("""
            select c.agent, c.enabled, c.expires_at > now() as valid_window,
                   c.manifest_sha, c.ceiling_microcny, c.total_microcny, c.call_microcny,
                   h.draft, coalesce((to_jsonb(c)->>'automatic_fixture')::boolean, false),
                   coalesce((select sum(reserved_microcny) from public.snapocr_comparisons
                             where agent = c.agent and approval_ref = c.approval_ref), 0) as spent
            from public.snapocr_comparison_config c
            join public.snapocr_agent_heads h on h.agent = c.agent
            order by c.agent
        """)
    except Exception as exc:
        return {"should_run": False, "reason": f"comparison_config_unavailable:{type(exc).__name__}", "agents": []}
    finally:
        db.run("rollback")

    ready_agents: list[str] = []
    reasons: list[str] = []
    for r in rows or []:
        agent, enabled, valid_window, sha, ceiling, total, call_cost, draft, automatic_fixture, spent = r
        if not enabled:
            reasons.append(f"{agent}:disabled")
            continue
        if not valid_window:
            reasons.append(f"{agent}:expired")
            continue
        if not draft:
            reasons.append(f"{agent}:no_draft")
            continue
        if not automatic_fixture and (not sha or sha == "0" * 64):
            reasons.append(f"{agent}:missing_manifest_sha")
            continue
        remaining = int(total or 0) - int(spent or 0)
        if remaining < int(call_cost or 0) or int(ceiling or 0) < int(call_cost or 0):
            reasons.append(f"{agent}:budget_exhausted")
            continue
        ready_agents.append(str(agent))

    if not rows:
        return {"should_run": False, "reason": "no_comparison_config", "agents": []}
    if ready_agents:
        return {"should_run": True, "reason": "ready", "agents": ready_agents}
    return {"should_run": False, "reason": ",".join(reasons) or "not_ready", "agents": []}


def main() -> None:
    parser = argparse.ArgumentParser(description="Read-only SnapOCR queue check & health report")
    parser.add_argument("--health-report", action="store_true", help="Emit Markdown queue health report and alerts")
    parser.add_argument("--summary-file", default="", help="Optional path to append Markdown summary")
    parser.add_argument("--check-comparison-ready", action="store_true", help="Check if guarded comparison should run")
    args = parser.parse_args()

    db = pg8000.native.Connection(
        **parse_db_url(os.environ["SUPABASE_DB_URL"]),
        ssl_context=database_ssl_context(),
        timeout=25,
    )
    try:
        if args.check_comparison_ready:
            print(json.dumps(check_comparison_ready(db), ensure_ascii=False))
            return
        res = run_check(db, health_report=args.health_report, summary_path=args.summary_file)
        if args.health_report:
            print(res.get("markdown", ""))
        print("Queue, upgrade log and active policy verified (read-only).")
    finally:
        db.close()


if __name__ == "__main__":
    main()
