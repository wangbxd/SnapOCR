from __future__ import annotations

import unittest

from auto_tune import (
    DEFAULT_OCR_SCENE_KEYWORDS,
    ELIGIBLE_SCENES,
    PendingSample,
    default_local_params,
    default_ocr_params,
    heuristic_tune_ocr_params,
    sanitize_local_params,
    sanitize_ocr_params,
    tune_scene_batch,
)
from local_offline_eval import evaluate_ocr_params_gate


class TestV083OcrEvolution(unittest.TestCase):
    def test_ocr_params_sanitize_clamps_bounds(self):
        malicious = {
            "trailing_gap_ratio": 9.9,
            "trailing_aspect_ratio": 0.5,
            "trailing_narrow_ratio": 0.99,
            "trailing_max_confidence": 0.1,
            "fragment_tilt_rad": 2.5,
            "fragment_short_latin_height": -0.2,
            "fragment_min_confidence": 0.99,
            "unexpected_field": "drop_me",
        }
        cleaned = sanitize_ocr_params(malicious)
        self.assertEqual(cleaned["trailing_gap_ratio"], 2.0)
        self.assertEqual(cleaned["trailing_aspect_ratio"], 2.2)
        self.assertEqual(cleaned["trailing_narrow_ratio"], 0.5)
        self.assertEqual(cleaned["trailing_max_confidence"], 0.45)
        self.assertEqual(cleaned["fragment_tilt_rad"], 0.65)
        self.assertEqual(cleaned["fragment_short_latin_height"], 0.02)
        self.assertEqual(cleaned["fragment_min_confidence"], 0.65)
        self.assertNotIn("unexpected_field", cleaned)

    def test_ocr_keywords_safe_incremental_merge_blocks_injection_and_never_clears_core(self):
        # Attempting to clear keywords or inject URLs/keys/PII must preserve core words & drop bad entries
        candidate = {
            "scene_keywords": {
                "receipt": [
                    "https://evil.com",
                    "sk-1234567890abcdef",
                    "13800138000",
                    "a",
                    "超长关键词超过十二个字符应该被丢弃",
                    "发票代码",
                ],
                "curved_pack": [],  # must NOT clear built-in core keywords
                "unknown_scene": ["非法场景词"],
            }
        }
        cleaned = sanitize_ocr_params(candidate)
        kw = cleaned["scene_keywords"]
        for core_word in DEFAULT_OCR_SCENE_KEYWORDS["receipt"]:
            self.assertIn(core_word, kw["receipt"])
        self.assertIn("发票代码", kw["receipt"])
        self.assertNotIn("https://evil.com", kw["receipt"])
        self.assertNotIn("sk-1234567890abcdef", kw["receipt"])
        self.assertNotIn("13800138000", kw["receipt"])
        self.assertEqual(kw["curved_pack"], DEFAULT_OCR_SCENE_KEYWORDS["curved_pack"])
        self.assertNotIn("unknown_scene", kw)

    def test_ocr_post_heuristic_tuning_and_offline_regression_gate(self):
        self.assertIn("ocr_post", ELIGIBLE_SCENES)
        base = default_ocr_params()

        # False deletion feedback tightens trailing trim and passes offline OCR gate
        samples = [
            PendingSample("o1", "ocr_post", "净含量500g", "净含量500", "local", "", "", "wrong_text", "误删正常字"),
        ]
        tuned, summary = heuristic_tune_ocr_params(samples, base)
        self.assertGreater(tuned["trailing_gap_ratio"], base["trailing_gap_ratio"])
        self.assertLess(tuned["trailing_max_confidence"], base["trailing_max_confidence"])
        self.assertIn("heuristic_ocr", summary)

        gate_ok = evaluate_ocr_params_gate(base, tuned)
        self.assertTrue(gate_ok["gate_passed"], msg=str(gate_ok["reasons"]))

        # Over-aggressive candidate that causes false deletion on normal lines MUST be blocked
        aggressive = dict(base)
        aggressive["trailing_gap_ratio"] = 0.85
        aggressive["trailing_max_confidence"] = 0.85
        gate_bad = evaluate_ocr_params_gate(base, aggressive)
        self.assertFalse(gate_bad["gate_passed"])
        self.assertTrue(any("normal_char_false_deletion_increased" in r for r in gate_bad["reasons"]))

    def test_translation_local_samples_tune_only_local_params_and_new_style_bounds(self):
        # Verify new V0.8.3 local_params bounds & semibold < heavy invariant
        clamped = sanitize_local_params({
            "texture_patchmatch_stddev": 99.0,
            "ink_weight_semibold": 0.36,
            "ink_weight_heavy": 0.35,  # below semibold + 0.06 -> must be lifted
        }, scene_tag="document")
        self.assertEqual(clamped["texture_patchmatch_stddev"], 35.0)
        self.assertEqual(clamped["ink_weight_semibold"], 0.36)
        self.assertGreaterEqual(clamped["ink_weight_heavy"], 0.42)

        # Verify translation local samples tune only local_params, keeping cloud prompt intact
        tr_base = {
            "prompt_template": "译图云端基线提示词不变。",
            "crop_margin_ratio": 0.40,
            "feather_ratio": 0.12,
            "recommended_models": ["qwen-image-edit-plus"],
            "timeout_seconds": 50,
            "local_params": default_local_params("translation"),
        }
        tr_samples = [
            PendingSample("t1", "translation", "Hello", "你好", "local", "", "", "style_mismatch", "译文字偏大，边缘不自然"),
        ]
        tuned, summary = tune_scene_batch("translation", tr_samples, tr_base)
        self.assertEqual(tuned["prompt_template"], tr_base["prompt_template"])
        self.assertLess(tuned["local_params"]["font_scale_bias"], tr_base["local_params"]["font_scale_bias"])
        self.assertGreater(tuned["local_params"]["feather_ratio"], tr_base["local_params"]["feather_ratio"])
        self.assertIn("heuristic_local", summary)


if __name__ == "__main__":
    unittest.main()
