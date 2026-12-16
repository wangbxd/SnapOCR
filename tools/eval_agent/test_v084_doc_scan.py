from __future__ import annotations

import unittest

from auto_tune import (
    ELIGIBLE_SCENES,
    PendingSample,
    default_doc_params,
    heuristic_tune_doc_params,
    sanitize_doc_params,
    sanitize_scene_policy,
)


class TestV084DocScan(unittest.TestCase):
    def test_doc_params_sanitize_clamps_bounds_and_drops_extra_keys(self):
        malicious = {
            "edge_min_confidence": 0.01,
            "rect_min_confidence": 1.5,
            "enhance_ev": -5.0,
            "enhance_shadow": 9.9,
            "enhance_contrast": 0.2,
            "enhance_sharpness": 5.0,
            "bw_brightness": -9.0,
            "bw_contrast": 9.0,
            "bw_sharpness": 0.0,
            "blur_laplacian_threshold": 999.0,
            "dark_luma_threshold": 5.0,
            "overexposed_ratio_threshold": 0.99,
            "evil_extra": "https://evil.example",
        }
        cleaned = sanitize_doc_params(malicious)
        self.assertEqual(cleaned["edge_min_confidence"], 0.30)
        self.assertEqual(cleaned["rect_min_confidence"], 0.85)
        self.assertEqual(cleaned["enhance_ev"], -0.10)
        self.assertEqual(cleaned["enhance_shadow"], 1.00)
        self.assertEqual(cleaned["enhance_contrast"], 1.00)
        self.assertEqual(cleaned["enhance_sharpness"], 0.90)
        self.assertEqual(cleaned["bw_brightness"], -0.10)
        self.assertEqual(cleaned["bw_contrast"], 2.80)
        self.assertEqual(cleaned["bw_sharpness"], 0.10)
        self.assertEqual(cleaned["blur_laplacian_threshold"], 160.0)
        self.assertEqual(cleaned["dark_luma_threshold"], 30.0)
        self.assertEqual(cleaned["overexposed_ratio_threshold"], 0.55)
        self.assertNotIn("evil_extra", cleaned)

    def test_heuristic_tune_doc_params_responds_to_gray_faint_and_false_alarm_notes(self):
        self.assertIn("doc_scan", ELIGIBLE_SCENES)
        base = default_doc_params()
        samples = [
            PendingSample("d1", "doc_scan", "", "", "local", "", "", "style_mismatch", "增强发灰，清晰度误报"),
            PendingSample("d2", "doc_scan", "", "", "local", "", "", "style_mismatch", "黑白字迹太淡，切边不准，反光漏报"),
        ]
        tuned, summary = heuristic_tune_doc_params(samples, base)
        self.assertGreater(tuned["enhance_ev"], base["enhance_ev"])
        self.assertGreater(tuned["enhance_contrast"], base["enhance_contrast"])
        self.assertLess(tuned["bw_brightness"], base["bw_brightness"])
        self.assertGreater(tuned["bw_contrast"], base["bw_contrast"])
        self.assertLess(tuned["edge_min_confidence"], base["edge_min_confidence"])
        self.assertLess(tuned["blur_laplacian_threshold"], base["blur_laplacian_threshold"])
        self.assertLess(tuned["overexposed_ratio_threshold"], base["overexposed_ratio_threshold"])
        self.assertIn("heuristic_doc", summary)

    def test_legacy_policy_without_doc_params_remains_valid(self):
        # Missing doc_params falls back cleanly to defaults without affecting scene policies
        defaults = sanitize_doc_params(None)
        self.assertEqual(defaults, default_doc_params())

        legacy_scene = {
            "prompt_template": "保留旧版策略。",
            "crop_margin_ratio": 0.40,
            "feather_ratio": 0.10,
            "recommended_models": ["qwen-image-edit-plus"],
            "timeout_seconds": 35,
        }
        sanitized = sanitize_scene_policy(legacy_scene, legacy_scene, scene_tag="document")
        self.assertEqual(sanitized["prompt_template"], "保留旧版策略。")


if __name__ == "__main__":
    unittest.main()
