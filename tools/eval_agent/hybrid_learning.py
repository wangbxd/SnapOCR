"""V0.7.6: Dual-Agent hybrid learning context assembly, special & global review
deduplication, grouped summarization, and anti-forgetting promotion gate.
"""
from __future__ import annotations

from collections import defaultdict
from dataclasses import dataclass, field
import datetime as dt
import time
from typing import Any

from memory_attribution import sanitize_memory_text

EXPLAINABLE_FAILURE_TYPES = frozenset({"mis_edit", "ghosting", "omission", "wrong_text", "style_mismatch"})


@dataclass(frozen=True)
class HybridLearningContext:
    agent: str
    scene: str
    should_trigger: bool
    new_sample_ids: list[str]
    new_sample_count: int
    success_refs: list[dict[str, Any]]
    failure_refs: list[dict[str, Any]]
    core_summary: dict[str, Any] | None
    baseline_version: str
    filtered_counts: dict[str, int] = field(default_factory=dict)


@dataclass(frozen=True)
class MergedReviewTask:
    agent: str
    mode: str  # incremental | special | global
    trigger_reasons: list[str]
    target_scenes: list[str]
    baseline_version: str
    dedup_key: str


@dataclass(frozen=True)
class HybridEvalReport:
    agent: str
    sample_count: int
    inc_first_turn_rate: float
    hyb_first_turn_rate: float
    inc_avg_correction_turns: float
    hyb_avg_correction_turns: float
    inc_text_accuracy: float
    hyb_text_accuracy: float
    inc_unintended_edit_rate: float
    hyb_unintended_edit_rate: float
    inc_historical_protection: float
    hyb_historical_protection: float
    avg_latency_ms: float
    estimated_microcny: int
    gate_passed: bool
    gate_reasons: list[str]


def assemble_hybrid_context(
    agent: str,
    scene: str,
    baseline_version: str,
    new_samples: list[dict[str, Any]],
    success_memories: list[dict[str, Any]],
    failure_memories: list[dict[str, Any]],
    core_summary: dict[str, Any] | None = None,
    *,
    history_enabled: bool = True,
    success_limit: int = 8,
    failure_limit: int = 4,
    batch_cap: int = 30,
) -> HybridLearningContext:
    """Assemble hybrid learning inputs without ever counting history as new samples."""
    filtered: dict[str, int] = defaultdict(int)
    seen_new: set[str] = set()
    valid_new_ids: list[str] = []

    for s in new_samples:
        sid = str(s.get("id", "")).strip()
        if not sid or sid in seen_new:
            filtered["duplicate_new"] += 1
            continue
        if s.get("is_benchmark", False):
            filtered["benchmark_excluded"] += 1
            continue
        if str(s.get("status", "pending_review")) != "pending_review":
            filtered["non_pending_new"] += 1
            continue
        if str(s.get("scene_tag", scene)) != scene:
            filtered["wrong_scene"] += 1
            continue
        seen_new.add(sid)
        valid_new_ids.append(sid)
        if len(valid_new_ids) >= batch_cap:
            break

    # History alone MUST NEVER trigger incremental learning.
    if not valid_new_ids:
        return HybridLearningContext(
            agent=agent, scene=scene, should_trigger=False,
            new_sample_ids=[], new_sample_count=0,
            success_refs=[], failure_refs=[],
            core_summary=None, baseline_version=baseline_version,
            filtered_counts=dict(filtered),
        )

    if not history_enabled:
        return HybridLearningContext(
            agent=agent, scene=scene, should_trigger=True,
            new_sample_ids=valid_new_ids, new_sample_count=len(valid_new_ids),
            success_refs=[], failure_refs=[],
            core_summary=None, baseline_version=baseline_version,
            filtered_counts=dict(filtered),
        )

    seen_sources: set[str] = set(valid_new_ids)
    selected_success: list[dict[str, Any]] = []
    for mem in success_memories:
        src = str(mem.get("sample_id") or mem.get("id") or "")
        if not src or src in seen_sources:
            filtered["duplicate_source"] += 1
            continue
        if mem.get("is_benchmark", False):
            filtered["benchmark_excluded"] += 1
            continue
        if mem.get("status") != "active" or mem.get("withdrawn", False):
            filtered["inactive_or_withdrawn"] += 1
            continue
        if mem.get("scope") != "shared_sanitized" or not mem.get("allow_memory_reuse", True):
            filtered["unauthorized_scope"] += 1
            continue
        if mem.get("agent") != agent or mem.get("scene") != scene:
            filtered["scope_mismatch"] += 1
            continue
        seen_sources.add(src)
        selected_success.append({
            "id": str(mem.get("id", src)),
            "title": sanitize_memory_text(str(mem.get("title", "")), 80),
            "lesson": sanitize_memory_text(str(mem.get("lesson", "")), 240),
        })
        if len(selected_success) >= max(0, min(10, success_limit)):
            break

    selected_failures: list[dict[str, Any]] = []
    for fail in failure_memories:
        src = str(fail.get("sample_id") or fail.get("id") or "")
        if not src or src in seen_sources:
            filtered["duplicate_source"] += 1
            continue
        if fail.get("is_benchmark", False):
            filtered["benchmark_excluded"] += 1
            continue
        if fail.get("status") != "active" or fail.get("withdrawn", False):
            filtered["inactive_or_withdrawn"] += 1
            continue
        if fail.get("attribution") != "correction" or fail.get("failure_type") not in EXPLAINABLE_FAILURE_TYPES:
            filtered["unexplainable_failure"] += 1
            continue
        if fail.get("agent") != agent or fail.get("scene") != scene:
            filtered["scope_mismatch"] += 1
            continue
        seen_sources.add(src)
        selected_failures.append({
            "id": str(fail.get("id", src)),
            "failure_type": fail["failure_type"],
            "failure_summary": sanitize_memory_text(str(fail.get("failure_summary", "")), 200),
            "guard_rule": sanitize_memory_text(str(fail.get("guard_rule", "")), 180),
        })
        if len(selected_failures) >= max(0, min(5, failure_limit)):
            break

    active_summary = None
    if core_summary and core_summary.get("status") == "active" and core_summary.get("agent") == agent:
        active_summary = {
            "version": int(core_summary.get("version", 1)),
            "summary_text": sanitize_memory_text(str(core_summary.get("summary_text", "")), 600),
            "protection_rules": [
                sanitize_memory_text(str(r), 120)
                for r in (core_summary.get("protection_rules") or [])[:8]
            ],
        }

    return HybridLearningContext(
        agent=agent,
        scene=scene,
        should_trigger=True,
        new_sample_ids=valid_new_ids,
        new_sample_count=len(valid_new_ids),
        success_refs=selected_success,
        failure_refs=selected_failures,
        core_summary=active_summary,
        baseline_version=baseline_version,
        filtered_counts=dict(filtered),
    )


def detect_special_review_trigger(
    agent: str,
    scene: str,
    failure_type: str,
    failures: list[dict[str, Any]],
    *,
    repeat_threshold: int = 3,
    window_days: int = 7,
    cooldown_hours: int = 24,
    last_special_at: dt.datetime | None = None,
    now: dt.datetime | None = None,
) -> tuple[bool, int]:
    """Count distinct independent cases (deduplicated by session_key) within window."""
    if failure_type not in EXPLAINABLE_FAILURE_TYPES:
        return False, 0
    current = now or dt.datetime.now(dt.timezone.utc)
    if last_special_at and (current - last_special_at).total_seconds() < cooldown_hours * 3600:
        return False, 0

    cutoff = current - dt.timedelta(days=window_days)
    distinct_keys: set[str] = set()
    for item in failures:
        if item.get("status", "active") != "active":
            continue
        if item.get("agent") != agent or item.get("scene") != scene or item.get("failure_type") != failure_type:
            continue
        if item.get("attribution") != "correction":
            continue
        created = item.get("created_at")
        if isinstance(created, dt.datetime) and created < cutoff:
            continue
        # Repeated retries in the SAME session share session_key -> counted once only.
        dedup_case = str(item.get("session_key") or item.get("sample_id") or item.get("id") or "").strip()
        if dedup_case:
            distinct_keys.add(dedup_case)

    return len(distinct_keys) >= repeat_threshold, len(distinct_keys)


def merge_review_triggers(
    agent: str,
    baseline_version: str,
    pending_triggers: list[dict[str, Any]],
) -> MergedReviewTask | None:
    """Merge overlapping triggers for the same agent while preserving all trigger reasons."""
    same_agent = [t for t in pending_triggers if t.get("agent") == agent]
    if not same_agent:
        return None
    mode_priority = {"global": 3, "special": 2, "incremental": 1}
    top_mode = max(same_agent, key=lambda t: mode_priority.get(str(t.get("mode", "incremental")), 0))["mode"]
    reasons: list[str] = []
    scenes: set[str] = set()
    for item in same_agent:
        for r in item.get("trigger_reasons") or [str(item.get("mode", "incremental"))]:
            if r not in reasons:
                reasons.append(r)
        for s in item.get("target_scenes") or []:
            scenes.add(str(s))
    ordered_scenes = sorted(scenes)
    dedup_key = f"{agent}:{top_mode}:{baseline_version}:{','.join(ordered_scenes)}"
    return MergedReviewTask(
        agent=agent,
        mode=top_mode,
        trigger_reasons=reasons,
        target_scenes=ordered_scenes,
        baseline_version=baseline_version,
        dedup_key=dedup_key,
    )


def plan_global_review(
    agent: str,
    experiences: list[dict[str, Any]],
    max_per_group: int = 3,
) -> dict[str, Any]:
    """Group representative experiences by (scene, category) then merge without raw images."""
    grouped: dict[tuple[str, str], list[str]] = defaultdict(list)
    for item in experiences:
        if item.get("agent") != agent or item.get("status", "active") != "active":
            continue
        scene = str(item.get("scene", ""))
        category = str(item.get("failure_type") or item.get("attribution") or "general")
        text = sanitize_memory_text(str(item.get("lesson") or item.get("guard_rule") or ""), 160)
        if scene and text and len(grouped[(scene, category)]) < max_per_group:
            grouped[(scene, category)].append(text)

    group_summaries = [
        {"scene": scene, "category": cat, "rules": rules}
        for (scene, cat), rules in sorted(grouped.items())
    ]
    merged_rules = [r for grp in group_summaries for r in grp["rules"]][:12]
    return {
        "agent": agent,
        "group_count": len(group_summaries),
        "groups": group_summaries,
        "merged_protection_rules": merged_rules,
        "raw_images_sent": 0,
    }


def evaluate_hybrid_vs_incremental(
    agent: str,
    benchmark_cases: list[dict[str, Any]],
    *,
    max_protection_drop: float = 0.01,
    estimated_microcny: int = 0,
) -> HybridEvalReport:
    """Compare pure incremental vs hybrid candidate on fixed benchmark cases.

    Even when new tasks improve, ANY historical protection regression exceeding
    max_protection_drop blocks promotion.
    """
    if not benchmark_cases:
        raise ValueError("Benchmark cases must not be empty")

    started = time.perf_counter()
    n = len(benchmark_cases)
    inc_first = sum(1 for c in benchmark_cases if c["incremental"]["first_turn_ok"]) / n
    hyb_first = sum(1 for c in benchmark_cases if c["hybrid"]["first_turn_ok"]) / n
    inc_turns = sum(int(c["incremental"]["correction_turns"]) for c in benchmark_cases) / n
    hyb_turns = sum(int(c["hybrid"]["correction_turns"]) for c in benchmark_cases) / n
    inc_acc = sum(float(c["incremental"]["text_accuracy"]) for c in benchmark_cases) / n
    hyb_acc = sum(float(c["hybrid"]["text_accuracy"]) for c in benchmark_cases) / n
    inc_err = sum(1 for c in benchmark_cases if c["incremental"]["unintended_edit"]) / n
    hyb_err = sum(1 for c in benchmark_cases if c["hybrid"]["unintended_edit"]) / n
    inc_prot = sum(float(c["incremental"]["historical_protection"]) for c in benchmark_cases) / n
    hyb_prot = sum(float(c["hybrid"]["historical_protection"]) for c in benchmark_cases) / n
    elapsed_ms = round((time.perf_counter() - started) * 1000.0, 3)

    reasons: list[str] = []
    if (inc_prot - hyb_prot) > max_protection_drop:
        reasons.append("historical_protection_regressed")
    if any(
        (float(c["incremental"]["historical_protection"]) - float(c["hybrid"]["historical_protection"])) > max_protection_drop
        for c in benchmark_cases
    ):
        if "historical_protection_regressed" not in reasons:
            reasons.append("historical_protection_case_regressed")
    if (inc_acc - hyb_acc) > 0.02:
        reasons.append("text_accuracy_regressed")
    if hyb_err > inc_err:
        reasons.append("unintended_edit_regressed")

    return HybridEvalReport(
        agent=agent,
        sample_count=n,
        inc_first_turn_rate=round(inc_first, 4),
        hyb_first_turn_rate=round(hyb_first, 4),
        inc_avg_correction_turns=round(inc_turns, 4),
        hyb_avg_correction_turns=round(hyb_turns, 4),
        inc_text_accuracy=round(inc_acc, 4),
        hyb_text_accuracy=round(hyb_acc, 4),
        inc_unintended_edit_rate=round(inc_err, 4),
        hyb_unintended_edit_rate=round(hyb_err, 4),
        inc_historical_protection=round(inc_prot, 4),
        hyb_historical_protection=round(hyb_prot, 4),
        avg_latency_ms=elapsed_ms,
        estimated_microcny=estimated_microcny,
        gate_passed=len(reasons) == 0,
        gate_reasons=reasons,
    )
