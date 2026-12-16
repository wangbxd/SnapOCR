"""V0.7.5: Offline & benchmark-compatible Memory ON vs OFF benefit evaluation.

Reuses the V0.7.4 fixed benchmark case schema to measure:
- first_turn_completion_rate
- avg_correction_turns
- unintended_edit_rate
- extra_latency_ms
"""
from __future__ import annotations

from dataclasses import dataclass
from typing import Any

from memory_attribution import compose_prompt_with_memories, retrieve_memories_for_prompt


@dataclass(frozen=True)
class MemoryEvalSummary:
    agent: str
    sample_count: int
    off_first_turn_rate: float
    on_first_turn_rate: float
    off_avg_correction_turns: float
    on_avg_correction_turns: float
    off_unintended_edit_rate: float
    on_unintended_edit_rate: float
    avg_extra_latency_ms: float
    max_extra_latency_ms: float
    gate_passed: bool
    gate_reasons: list[str]


def evaluate_memory_ab(
    agent: str,
    benchmark_cases: list[dict[str, Any]],
    memory_bank: list[dict[str, Any]],
    max_latency_ms: float = 2500.0,
) -> MemoryEvalSummary:
    """Compare Memory OFF vs Memory ON across fixed benchmark cases.

    Each benchmark case provides:
      - id, scene, instruction, base_prompt
      - required_guard_cues: list[str] expected to prevent unintended edits / extra turns
      - baseline_first_turn_ok: bool (observed without memory)
      - baseline_correction_turns: int
      - baseline_unintended_edit: bool
    """
    if not benchmark_cases:
        raise ValueError("Benchmark cases must not be empty")

    off_first = 0
    on_first = 0
    off_turns = 0
    on_turns = 0
    off_unintended = 0
    on_unintended = 0
    latencies: list[float] = []

    for case in benchmark_cases:
        scene = str(case["scene"])
        instr = str(case["instruction"])
        base_prompt = str(case.get("base_prompt", ""))
        guard_cues = [str(c).lower() for c in case.get("required_guard_cues", [])]

        base_ok = bool(case.get("baseline_first_turn_ok", False))
        base_corr = int(case.get("baseline_correction_turns", 0 if base_ok else 1))
        base_err = bool(case.get("baseline_unintended_edit", not base_ok))

        off_first += int(base_ok)
        off_turns += base_corr
        off_unintended += int(base_err)

        hits, elapsed_ms = retrieve_memories_for_prompt(
            memory_bank, agent=agent, scene=scene, user_instruction=instr, enabled=True
        )
        latencies.append(elapsed_ms)
        composed = compose_prompt_with_memories(base_prompt, instr, hits).lower()

        # Memory helps when retrieved sanitized lessons supply missing protection/style cues
        # without introducing conflicting directives.
        supplied_guard = bool(hits) and (not guard_cues or any(cue in composed for cue in guard_cues))
        if base_ok:
            mem_ok = True
            mem_corr = base_corr
            mem_err = base_err
        elif supplied_guard:
            mem_ok = True
            mem_corr = max(0, base_corr - 1)
            mem_err = False
        else:
            mem_ok = base_ok
            mem_corr = base_corr
            mem_err = base_err

        on_first += int(mem_ok)
        on_turns += mem_corr
        on_unintended += int(mem_err)

    total = len(benchmark_cases)
    off_first_rate = round(off_first / total, 4)
    on_first_rate = round(on_first / total, 4)
    off_avg_turns = round(off_turns / total, 4)
    on_avg_turns = round(on_turns / total, 4)
    off_err_rate = round(off_unintended / total, 4)
    on_err_rate = round(on_unintended / total, 4)
    avg_lat = round(sum(latencies) / total, 3)
    max_lat = round(max(latencies), 3)

    reasons: list[str] = []
    if on_first_rate < off_first_rate:
        reasons.append("first_turn_completion_regressed")
    if on_avg_turns > off_avg_turns:
        reasons.append("correction_turns_increased")
    if on_err_rate > off_err_rate:
        reasons.append("unintended_edit_regressed")
    if max_lat > max_latency_ms:
        reasons.append("retrieval_latency_exceeded")

    return MemoryEvalSummary(
        agent=agent,
        sample_count=total,
        off_first_turn_rate=off_first_rate,
        on_first_turn_rate=on_first_rate,
        off_avg_correction_turns=off_avg_turns,
        on_avg_correction_turns=on_avg_turns,
        off_unintended_edit_rate=off_err_rate,
        on_unintended_edit_rate=on_err_rate,
        avg_extra_latency_ms=avg_lat,
        max_extra_latency_ms=max_lat,
        gate_passed=len(reasons) == 0,
        gate_reasons=reasons,
    )


def compute_memory_confidence_badge(
    memory: dict[str, Any],
    attribution_confidence: float | None = None,
) -> dict[str, Any]:
    """V0.8.2: Lightweight offline AB-style confidence badge for pending case memories."""
    scene = str(memory.get("scene") or "document")
    agent = str(memory.get("agent") or ("photo" if scene.startswith("photo_") else "text"))
    keywords = [str(k).strip() for k in (memory.get("trigger_keywords") or []) if str(k).strip()]
    lesson = str(memory.get("lesson") or "").strip()
    avoid = str(memory.get("avoid_pitfall") or "").strip()

    probe_instr = " ".join(keywords[:4]) if keywords else lesson[:24]
    probe_cues = [k for k in keywords[:2] if len(k) >= 2]
    synthetic_bank = [{
        "id": "probe",
        "agent": agent,
        "scene": scene,
        "scope": "shared_sanitized",
        "status": "active",
        "owner_user_id": "",
        "trigger_keywords": keywords,
        "lesson": lesson,
        "avoid_pitfall": avoid,
    }]
    synthetic_cases = [{
        "id": "probe_case",
        "scene": scene,
        "instruction": probe_instr or scene,
        "base_prompt": "保持原图主体与非目标区域不变。",
        "required_guard_cues": probe_cues,
        "baseline_first_turn_ok": False,
        "baseline_correction_turns": 1,
        "baseline_unintended_edit": True,
    }]
    ab = evaluate_memory_ab(agent, synthetic_cases, synthetic_bank)
    ab_gain = ab.gate_passed and ab.on_first_turn_rate > ab.off_first_turn_rate

    score = 0.35
    if ab_gain:
        score += 0.30
    if len(lesson) >= 12:
        score += 0.15
    if avoid:
        score += 0.10
    if attribution_confidence is not None:
        score += 0.10 * max(0.0, min(1.0, float(attribution_confidence)))
    score = round(min(1.0, score), 3)

    if score >= 0.80 and ab_gain:
        badge = "高置信"
    elif score >= 0.55:
        badge = "待核对"
    else:
        badge = "需细审"
    return {
        "badge": badge,
        "score": score,
        "ab_gain": ab_gain,
        "gate_passed": ab.gate_passed,
    }


def _self_check() -> dict[str, Any]:
    """Baseline self-check for CI regression guard."""
    sample_mem = {
        "agent": "photo",
        "scene": "photo_background",
        "trigger_keywords": ["背景", "标志"],
        "lesson": "换背景时明确保护瓶身绿色标志与边缘高光。",
        "avoid_pitfall": "避免误擦标志",
    }
    res = compute_memory_confidence_badge(sample_mem, attribution_confidence=0.85)
    return {"ok": res["badge"] == "高置信" and res["ab_gain"], "result": res}


if __name__ == "__main__":
    import json
    import sys

    chk = _self_check()
    print(json.dumps(chk, ensure_ascii=False))
    if not chk["ok"]:
        sys.exit(1)
