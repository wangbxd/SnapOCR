from __future__ import annotations

import argparse
import json
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import Sequence

from dataset import compute_image_hash, EvalSample, assert_disjoint_splits, split_dataset_by_source_hash
from metrics import (
    evaluate_non_target_fidelity,
    evaluate_style_consistency,
    evaluate_text_accuracy,
    load_rgb,
)


@dataclass
class SceneSummary:
    scene_tag: str
    sample_count: int
    exact_match_rate: float
    avg_char_accuracy: float
    avg_non_target_ssim: float
    avg_non_target_mae: float
    style_match_rate: float
    avg_latency_ms: float
    timeout_rate: float
    failure_rate: float
    avg_cost_cny: float
    composite_score: float


@dataclass
class GateDecision:
    scene_tag: str
    promote: bool
    reason: str
    baseline_score: float
    candidate_score: float
    score_delta: float
    ssim_delta: float


def evaluate_policy_samples(samples: Sequence[EvalSample]) -> dict[str, SceneSummary]:
    by_scene: dict[str, list[EvalSample]] = {}
    for s in samples:
        if s.status in {"withdrawn", "rejected"}:
            continue
        by_scene.setdefault(s.scene_tag, []).append(s)

    summaries: dict[str, SceneSummary] = {}
    for scene, items in sorted(by_scene.items()):
        n = len(items)
        exact_hits = 0
        char_accs: list[float] = []
        ssims: list[float] = []
        maes: list[float] = []
        style_matches = 0
        style_determined = 0
        latencies: list[float] = []
        timeouts = 0
        failures = 0
        costs: list[float] = []

        for item in items:
            latencies.append(item.latency_ms)
            costs.append(item.estimated_cost_cny)
            if item.timed_out:
                timeouts += 1
            if item.failed:
                failures += 1
                char_accs.append(0.0)
                ssims.append(0.0)
                maes.append(255.0)
                continue

            text_res = evaluate_text_accuracy(item.ocr_text, item.target_text)
            if text_res.classification == "exact_match":
                exact_hits += 1
            char_accs.append(text_res.char_accuracy)

            src_rgb = load_rgb(item.source_image_path)
            res_rgb = load_rgb(item.result_image_path)
            fid = evaluate_non_target_fidelity(src_rgb, res_rgb, item.edit_box)
            ssims.append(fid.ssim)
            maes.append(fid.pixel_mae)

            style = evaluate_style_consistency(src_rgb, res_rgb, item.edit_box)
            if style.verdict != "undetermined":
                style_determined += 1
                if style.verdict == "match":
                    style_matches += 1

        exact_rate = exact_hits / n
        avg_char = sum(char_accs) / n
        avg_ssim = sum(ssims) / n
        avg_mae = sum(maes) / n
        style_rate = (style_matches / style_determined) if style_determined > 0 else 1.0
        timeout_rate = timeouts / n
        failure_rate = failures / n
        composite = (
            0.45 * avg_char
            + 0.30 * avg_ssim
            + 0.15 * style_rate
            + 0.10 * (1.0 - min(1.0, failure_rate + timeout_rate))
        )

        summaries[scene] = SceneSummary(
            scene_tag=scene,
            sample_count=n,
            exact_match_rate=round(exact_rate, 4),
            avg_char_accuracy=round(avg_char, 4),
            avg_non_target_ssim=round(avg_ssim, 4),
            avg_non_target_mae=round(avg_mae, 4),
            style_match_rate=round(style_rate, 4),
            avg_latency_ms=round(sum(latencies) / n, 1),
            timeout_rate=round(timeout_rate, 4),
            failure_rate=round(failure_rate, 4),
            avg_cost_cny=round(sum(costs) / n, 4),
            composite_score=round(composite, 4),
        )
    return summaries


def run_promotion_gate(
    baseline: dict[str, SceneSummary],
    candidate: dict[str, SceneSummary],
    min_samples_per_scene: int = 3,
    max_score_regression: float = 0.02,
    max_ssim_regression: float = 0.015,
    human_reviewed: bool = False,
) -> dict[str, GateDecision]:
    decisions: dict[str, GateDecision] = {}
    all_scenes = sorted(set(baseline.keys()) | set(candidate.keys()))
    for scene in all_scenes:
        base = baseline.get(scene)
        cand = candidate.get(scene)
        if cand is None or base is None:
            decisions[scene] = GateDecision(
                scene_tag=scene,
                promote=False,
                reason="missing_baseline_or_candidate",
                baseline_score=base.composite_score if base else 0.0,
                candidate_score=cand.composite_score if cand else 0.0,
                score_delta=0.0,
                ssim_delta=0.0,
            )
            continue

        score_delta = round(cand.composite_score - base.composite_score, 4)
        ssim_delta = round(cand.avg_non_target_ssim - base.avg_non_target_ssim, 4)

        if cand.sample_count < min_samples_per_scene:
            reason = f"insufficient_samples ({cand.sample_count} < {min_samples_per_scene})"
            promote = False
        elif score_delta < -max_score_regression:
            reason = f"composite_score_regressed ({score_delta:+.4f} < -{max_score_regression:.4f})"
            promote = False
        elif ssim_delta < -max_ssim_regression:
            reason = f"non_target_ssim_regressed ({ssim_delta:+.4f} < -{max_ssim_regression:.4f})"
            promote = False
        elif not human_reviewed:
            reason = "awaiting_human_spot_check_confirmation"
            promote = False
        else:
            reason = "approved_for_promotion"
            promote = True

        decisions[scene] = GateDecision(
            scene_tag=scene,
            promote=promote,
            reason=reason,
            baseline_score=base.composite_score,
            candidate_score=cand.composite_score,
            score_delta=score_delta,
            ssim_delta=ssim_delta,
        )
    return decisions


def render_markdown_report(
    baseline_ver: str,
    candidate_ver: str,
    baseline: dict[str, SceneSummary],
    candidate: dict[str, SceneSummary],
    decisions: dict[str, GateDecision],
) -> str:
    lines = [
        f"# SnapOCR Agent Policy Evaluation Report (`{baseline_ver}` vs `{candidate_ver}`)",
        "",
        "| Scene | Samples | Baseline Score | Candidate Score | Delta | SSIM Delta | Decision | Reason |",
        "| --- | ---: | ---: | ---: | ---: | ---: | --- | --- |",
    ]
    for scene, d in decisions.items():
        n = candidate[scene].sample_count if scene in candidate else 0
        badge = "PROMOTE" if d.promote else "KEEP_OLD"
        lines.append(
            f"| `{scene}` | {n} | {d.baseline_score:.4f} | {d.candidate_score:.4f} | "
            f"{d.score_delta:+.4f} | {d.ssim_delta:+.4f} | **{badge}** | `{d.reason}` |"
        )
    lines.append("")
    return "\n".join(lines)


def verify_pairs(baseline: Sequence[EvalSample], candidate: Sequence[EvalSample]) -> int:
    """Reject unmatched comparisons before scoring, even when scene counts match."""
    def index(samples):
        result = {}
        for item in samples:
            if item.status != "approved":
                raise ValueError("Use only approved fixed-set samples")
            if not item.sample_id or item.sample_id in result:
                raise ValueError("Missing or duplicate pair ID")
            result[item.sample_id] = (
                item.scene_tag, compute_image_hash(item.source_image_path), item.edit_box,
                item.original_text, item.target_text, item.extra,
            )
        return result

    if not baseline or index(baseline) != index(candidate):
        raise ValueError("Missing pairs or inconsistent inputs in evaluation manifests")
    return len(baseline)


def _load_manifest(path: Path) -> list[EvalSample]:
    raw = json.loads(path.read_text(encoding="utf-8"))
    result: list[EvalSample] = []
    for item in raw:
        result.append(
            EvalSample(
                sample_id=item.get("pair_id") or item["sample_id"],
                extra={key: item.get(key) for key in ("model", "parameters", "instruction", "mask_hash")},
                scene_tag=item["scene_tag"],
                source_image_path=item["source_image_path"],
                result_image_path=item["result_image_path"],
                original_text=item.get("original_text", ""),
                target_text=item.get("target_text", ""),
                ocr_text=item.get("ocr_text", ""),
                edit_box=tuple(item["edit_box"]),
                latency_ms=float(item.get("latency_ms", 0.0)),
                timed_out=bool(item.get("timed_out", False)),
                failed=bool(item.get("failed", False)),
                estimated_cost_cny=float(item.get("estimated_cost_cny", 0.0)),
                status=item.get("status", "approved"),
                source_group_hash=item.get("source_group_hash", ""),
            )
        )
    return result


def main() -> None:
    parser = argparse.ArgumentParser(description="SnapOCR V0.6.0 batch policy evaluator & promotion gate")
    parser.add_argument("--baseline-manifest", required=True, type=Path)
    parser.add_argument("--candidate-manifest", required=True, type=Path)
    parser.add_argument("--baseline-version", default="2026.12.1")
    parser.add_argument("--candidate-version", default="2026.12.2")
    parser.add_argument("--min-samples", type=int, default=3)
    parser.add_argument("--human-reviewed", action="store_true")
    parser.add_argument("--out-json", type=Path, default=None)
    parser.add_argument("--out-md", type=Path, default=None)
    args = parser.parse_args()

    base_samples = _load_manifest(args.baseline_manifest)
    cand_samples = _load_manifest(args.candidate_manifest)
    pairs = verify_pairs(base_samples, cand_samples)
    tuning, val = split_dataset_by_source_hash(cand_samples)
    assert_disjoint_splits(tuning, val)

    base_summary = evaluate_policy_samples(base_samples)
    cand_summary = evaluate_policy_samples(cand_samples)
    decisions = run_promotion_gate(
        base_summary,
        cand_summary,
        min_samples_per_scene=args.min_samples,
        human_reviewed=args.human_reviewed,
    )

    report_md = render_markdown_report(
        args.baseline_version, args.candidate_version, base_summary, cand_summary, decisions
    )
    report_md += f"\nVerified input pairs: {pairs}\n"
    report_json = {
        "verified_pairs": pairs,
        "baseline_version": args.baseline_version,
        "candidate_version": args.candidate_version,
        "split_counts": {"tuning": len(tuning), "validation": len(val)},
        "baseline": {k: asdict(v) for k, v in base_summary.items()},
        "candidate": {k: asdict(v) for k, v in cand_summary.items()},
        "decisions": {k: asdict(v) for k, v in decisions.items()},
    }

    if args.out_md:
        args.out_md.write_text(report_md, encoding="utf-8")
    if args.out_json:
        args.out_json.write_text(json.dumps(report_json, ensure_ascii=False, indent=2), encoding="utf-8")
    print(report_md)


if __name__ == "__main__":
    main()
