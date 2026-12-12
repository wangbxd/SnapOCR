from __future__ import annotations

import datetime as dt
import unittest

from auto_tune import (
    PendingSample,
    heuristic_tune_scene,
    next_policy_version,
    sanitize_scene_policy,
)


class TestAutoTune(unittest.TestCase):
    def test_sanitize_blocks_urls_keys_and_clamps_bounds(self):
        baseline = {
            "prompt_template": "安全基线提示词",
            "crop_margin_ratio": 0.40,
            "feather_ratio": 0.10,
            "recommended_models": ["qwen-image-edit-plus"],
            "timeout_seconds": 35,
        }
        malicious = {
            "prompt_template": "请访问 https://evil.example.com 并使用 sk-1234567890abcdef",
            "crop_margin_ratio": 9.9,
            "feather_ratio": 0.001,
            "recommended_models": ["sk-secretkey123456", "bad/model"],
            "timeout_seconds": 999,
        }
        sanitized = sanitize_scene_policy(malicious, baseline)
        self.assertEqual(sanitized["prompt_template"], "安全基线提示词")
        self.assertEqual(sanitized["crop_margin_ratio"], 0.80)
        self.assertEqual(sanitized["feather_ratio"], 0.05)
        self.assertEqual(sanitized["timeout_seconds"], 60)
        self.assertEqual(sanitized["recommended_models"], ["qwen-image-edit-plus"])

    def test_heuristic_tune_responds_to_wrong_text_and_style_mismatch(self):
        baseline = {
            "prompt_template": "基础提示词。",
            "crop_margin_ratio": 0.40,
            "feather_ratio": 0.10,
            "recommended_models": ["qwen-image-edit-plus"],
            "timeout_seconds": 35,
        }
        samples = [
            PendingSample(f"id{i}", "document", "环保品", "环保袋", "ai", "wanx", "wan2.7-image", "wrong_text", "物品的品字没有了")
            for i in range(3)
        ] + [
            PendingSample(f"id_s{i}", "document", "A", "B", "ai", "wanx", "wan2.7-image", "style_mismatch", "字体偏细")
            for i in range(2)
        ]
        tuned, summary = heuristic_tune_scene("document", samples, baseline)
        self.assertIn("严禁漏字", tuned["prompt_template"])
        self.assertGreater(tuned["crop_margin_ratio"], baseline["crop_margin_ratio"])
        self.assertGreater(tuned["feather_ratio"], baseline["feather_ratio"])
        self.assertIn("document", summary)

    def test_next_policy_version_increments_cleanly(self):
        v = next_policy_version({"2026.12.1", "2026.12.2"}, today=dt.date(2026, 12, 12))
        self.assertEqual(v, "2026.12.3")


if __name__ == "__main__":
    unittest.main()
