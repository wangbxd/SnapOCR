from __future__ import annotations

import tempfile
import unittest
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw

from dataset import EvalSample, assert_disjoint_splits, split_dataset_by_source_hash
from run_eval import verify_pairs, evaluate_policy_samples, render_markdown_report, run_promotion_gate


def _make_synthetic_patch(path: Path, bg=(245, 245, 245), fg=(20, 20, 20), corrupt_bg=False) -> None:
    img = Image.new("RGB", (160, 80), bg)
    draw = ImageDraw.Draw(img)
    # Border reference pattern (non-target region)
    draw.rectangle([4, 4, 155, 75], outline=(180, 180, 180), width=2)
    # Target glyph strokes inside (40, 20, 120, 60)
    draw.rectangle([50, 28, 62, 54], fill=fg)
    draw.rectangle([72, 28, 84, 54], fill=fg)
    draw.rectangle([94, 28, 106, 54], fill=fg)
    if corrupt_bg:
        # Simulate accidental background overwrite outside edit_box
        draw.rectangle([0, 0, 159, 18], fill=(10, 10, 10))
        draw.rectangle([0, 62, 159, 79], fill=(10, 10, 10))
    img.save(path)


class TestEvalAgentPipeline(unittest.TestCase):
    def test_fixed_input_pairs(self):
        from dataclasses import replace
        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp) / "source.png"
            other = Path(tmp) / "other.png"
            _make_synthetic_patch(source)
            _make_synthetic_patch(other, corrupt_bg=True)
            item = EvalSample("a", "document", str(source), str(source), "1", "2", "2", (40, 20, 120, 60))
            self.assertEqual(verify_pairs([item], [replace(item, result_image_path=str(other))]), 1)
            for changed in ([], [item, item], [replace(item, target_text="3")],
                            [replace(item, source_image_path=str(other))], [replace(item, status="withdrawn")],
                            [replace(item, extra={"model": "other"})]):
                with self.assertRaises(ValueError):
                    verify_pairs([item], changed)

    def test_hash_split_isolation_and_withdrawn_exclusion(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp) / "src.png"
            _make_synthetic_patch(p)
            samples = [
                EvalSample("s1", "document", str(p), str(p), "100", "200", "200", (40, 20, 120, 60), source_group_hash="hashA"),
                EvalSample("s2", "document", str(p), str(p), "101", "201", "201", (40, 20, 120, 60), source_group_hash="hashA"),
                EvalSample("s3", "document", str(p), str(p), "102", "202", "202", (40, 20, 120, 60), source_group_hash="hashB"),
                EvalSample("s4", "document", str(p), str(p), "103", "203", "203", (40, 20, 120, 60), status="withdrawn", source_group_hash="hashC"),
            ]
            tuning, val = split_dataset_by_source_hash(samples, validation_ratio=0.5)
            assert_disjoint_splits(tuning, val)
            all_ids = {s.sample_id for s in tuning + val}
            self.assertNotIn("s4", all_ids)
            self.assertEqual(len(all_ids), 3)

    def test_promotion_gate_blocks_regression_and_requires_human_review(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            src = root / "src.png"
            good_res = root / "good.png"
            bad_res = root / "bad.png"
            _make_synthetic_patch(src)
            _make_synthetic_patch(good_res)
            _make_synthetic_patch(bad_res, fg=(220, 30, 30), corrupt_bg=True)

            baseline_samples = []
            candidate_samples = []
            for i in range(3):
                # Scene 1: document -> candidate improves slightly
                baseline_samples.append(
                    EvalSample(f"doc_{i}", "document", str(src), str(good_res), "3556", "3557", "3557", (40, 20, 120, 60), latency_ms=2200)
                )
                candidate_samples.append(
                    EvalSample(f"doc_{i}", "document", str(src), str(good_res), "3556", "3557", "3557", (40, 20, 120, 60), latency_ms=1900)
                )
                # Scene 2: embossed -> candidate regresses heavily (wrong text + corrupted background)
                baseline_samples.append(
                    EvalSample(f"emb_{i}", "embossed", str(src), str(good_res), "A01", "A02", "A02", (40, 20, 120, 60), latency_ms=3000)
                )
                candidate_samples.append(
                    EvalSample(f"emb_{i}", "embossed", str(src), str(bad_res), "A01", "A02", "X99", (40, 20, 120, 60), latency_ms=3500)
                )

            self.assertEqual(verify_pairs(baseline_samples, candidate_samples), 6)
            base_sum = evaluate_policy_samples(baseline_samples)
            cand_sum = evaluate_policy_samples(candidate_samples)

            # Without human review, even good scene must not auto-promote
            decisions_unreviewed = run_promotion_gate(base_sum, cand_sum, min_samples_per_scene=3, human_reviewed=False)
            self.assertFalse(decisions_unreviewed["document"].promote)
            self.assertEqual(decisions_unreviewed["document"].reason, "awaiting_human_spot_check_confirmation")
            self.assertFalse(decisions_unreviewed["embossed"].promote)

            # With human review, good scene promotes while regressed scene stays blocked
            decisions_reviewed = run_promotion_gate(base_sum, cand_sum, min_samples_per_scene=3, human_reviewed=True)
            self.assertTrue(decisions_reviewed["document"].promote)
            self.assertFalse(decisions_reviewed["embossed"].promote)
            self.assertIn("regressed", decisions_reviewed["embossed"].reason)

            md = render_markdown_report("2026.12.1", "2026.12.2", base_sum, cand_sum, decisions_reviewed)
            self.assertIn("PROMOTE", md)
            self.assertIn("KEEP_OLD", md)


if __name__ == "__main__":
    unittest.main()
