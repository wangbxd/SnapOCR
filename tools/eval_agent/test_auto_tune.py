from __future__ import annotations

import datetime as dt
import unittest

from auto_tune import (
    ALLOWED_SCENES,
    PHOTO_PROMPTS,
    PendingSample,
    photo_baseline,
    build_multimodal_user_content,
    heuristic_tune_scene,
    next_policy_version,
    sanitize_scene_policy,
    sanitize_session_history,
)


class TestAutoTune(unittest.TestCase):
    def test_photo_scenes_tune_independently_without_text_replacement(self):
        self.assertNotIn("photo_local", ALLOWED_SCENES)
        for tag in PHOTO_PROMPTS:
            self.assertIn(tag, ALLOWED_SCENES)
            baseline = photo_baseline(tag)
            samples = [PendingSample(str(i), tag, "", "", "ai", "", "", outcome, "")
                       for i, outcome in enumerate(("wrong_text", "style_mismatch", "failed"))]
            result, _ = heuristic_tune_scene(tag, samples, baseline)
            self.assertIn("非目标文字", result["prompt_template"])
            self.assertIn("残影", result["prompt_template"])
            self.assertNotIn("渲染目标文字", result["prompt_template"])
            self.assertEqual(result["crop_margin_ratio"], baseline["crop_margin_ratio"])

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

    def test_session_history_sanitizes_secrets_and_urls(self):
        raw = [
            {
                "step": 1,
                "operation": "局部 AI",
                "provider": "wanx",
                "model": "wan2.7-image",
                "instruction": "行间距宽一点 https://evil.com sk-1234567890abcdef",
                "notice": "OCR 回读少了品字",
            }
        ]
        cleaned = sanitize_session_history(raw)
        self.assertEqual(len(cleaned), 1)
        self.assertNotIn("https://", cleaned[0]["instruction"])
        self.assertNotIn("sk-1234567890", cleaned[0]["instruction"])
        blocks, img_cnt = build_multimodal_user_content(
            "document",
            [PendingSample("id1", "document", "环保降解产品", "环保降品", "ai", "wanx", "wan2.7-image", "wrong_text", "漏字", session_history=raw)],
            {"prompt_template": "base", "crop_margin_ratio": 0.4, "feather_ratio": 0.1, "timeout_seconds": 35},
        )
        self.assertEqual(img_cnt, 0)
        self.assertIn("session_history", blocks[0]["text"])


if __name__ == "__main__":
    unittest.main()
