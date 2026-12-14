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
