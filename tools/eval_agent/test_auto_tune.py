from __future__ import annotations

import datetime as dt
import unittest

from auto_tune import (
    ALLOWED_SCENES,
    ELIGIBLE_SCENES,
    PHOTO_PROMPTS,
    PendingSample,
    default_local_params,
    heuristic_tune_local_params,
    photo_baseline,
    build_multimodal_user_content,
    heuristic_tune_scene,
    next_policy_version,
    sanitize_local_params,
    sanitize_scene_policy,
    sanitize_session_history,
    tune_scene_batch,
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

    def test_local_params_sanitize_clamps_bounds_and_enforces_odd_patch_size(self):
        raw = {
            "bg_sample_margin_px": 999,
            "feather_ratio": -0.5,
            "noise_match_strength": 5.0,
            "soft_blur_radius": 9.0,
            "lighting_blend_strength": -2.0,
            "font_scale_bias": 2.5,
            "patch_size_px": 10,  # even -> must become 11
            "patch_search_radius_px": 4,
            "patch_iterations": 99,
            "malicious_extra_key": "https://evil.example.com",
        }
        cleaned = sanitize_local_params(raw, scene_tag="curved_pack")
        self.assertEqual(cleaned["bg_sample_margin_px"], 20)
        self.assertEqual(cleaned["feather_ratio"], 0.0)
        self.assertEqual(cleaned["noise_match_strength"], 1.0)
        self.assertEqual(cleaned["soft_blur_radius"], 1.5)
        self.assertEqual(cleaned["lighting_blend_strength"], 0.0)
        self.assertEqual(cleaned["font_scale_bias"], 1.15)
        self.assertEqual(cleaned["patch_size_px"], 11)
        self.assertEqual(cleaned["patch_search_radius_px"], 16)
        self.assertEqual(cleaned["patch_iterations"], 5)
        self.assertNotIn("malicious_extra_key", cleaned)

        # Even upper-bound 14 -> 15; below-lower-bound 2 -> 5
        self.assertEqual(sanitize_local_params({"patch_size_px": 14})["patch_size_px"], 15)
        self.assertEqual(sanitize_local_params({"patch_size_px": 2})["patch_size_px"], 5)

    def test_local_samples_tune_only_local_params_without_touching_cloud_prompt(self):
        self.assertIn("photo_local", ELIGIBLE_SCENES)
        baseline = {
            "prompt_template": "原始云端提示词不可改动。",
            "crop_margin_ratio": 0.50,
            "feather_ratio": 0.14,
            "recommended_models": ["doubao-seedream-4-5-251128"],
            "timeout_seconds": 45,
            "local_params": default_local_params("curved_pack"),
        }
        local_samples = [
            PendingSample("l1", "curved_pack", "2026", "2027", "local", "", "", "style_mismatch", "贴纸感强，背景不融"),
            PendingSample("l2", "curved_pack", "500ml", "600ml", "local", "", "", "style_mismatch", "边缘不自然有点生硬"),
        ]
        tuned, summary = tune_scene_batch("curved_pack", local_samples, baseline)
        self.assertEqual(tuned["prompt_template"], baseline["prompt_template"])
        self.assertEqual(tuned["crop_margin_ratio"], baseline["crop_margin_ratio"])
        self.assertEqual(tuned["feather_ratio"], baseline["feather_ratio"])
        self.assertEqual(tuned["recommended_models"], baseline["recommended_models"])
        self.assertEqual(tuned["timeout_seconds"], baseline["timeout_seconds"])
        self.assertGreater(tuned["local_params"]["lighting_blend_strength"], baseline["local_params"]["lighting_blend_strength"])
        self.assertGreater(tuned["local_params"]["feather_ratio"], baseline["local_params"]["feather_ratio"])
        self.assertIn("heuristic_local", summary)

        # photo_local only updates local_params and never mutates prompt_template
        pl_base = photo_baseline("photo_local")
        pl_samples = [
            PendingSample("p1", "photo_local", "", "", "local", "", "", "style_mismatch", "斜纹消除后有拉丝残影"),
        ]
        pl_tuned, _ = tune_scene_batch("photo_local", pl_samples, pl_base)
        self.assertEqual(pl_tuned["prompt_template"], pl_base["prompt_template"])
        self.assertGreater(pl_tuned["local_params"]["patch_search_radius_px"], pl_base["local_params"]["patch_search_radius_px"])
        self.assertGreater(pl_tuned["local_params"]["patch_iterations"], pl_base["local_params"]["patch_iterations"])

    def test_heuristic_local_tune_responds_to_streaking_sticker_and_edge_notes(self):
        base = default_local_params("document")
        samples = [
            PendingSample("s1", "document", "A", "B", "local", "", "", "style_mismatch", "有拉丝和残影"),
            PendingSample("s2", "document", "A", "B", "local", "", "", "style_mismatch", "贴纸感太亮背景不融"),
            PendingSample("s3", "document", "A", "B", "local", "", "", "style_mismatch", "边缘不自然接缝明显，字偏大"),
        ]
        tuned, _ = heuristic_tune_local_params("document", samples, base)
        self.assertEqual(tuned["patch_search_radius_px"], base["patch_search_radius_px"] + 8)
        self.assertEqual(tuned["patch_iterations"], base["patch_iterations"] + 1)
        self.assertAlmostEqual(tuned["lighting_blend_strength"], base["lighting_blend_strength"] + 0.12, places=3)
        self.assertAlmostEqual(tuned["noise_match_strength"], base["noise_match_strength"] + 0.08, places=3)
        self.assertAlmostEqual(tuned["feather_ratio"], base["feather_ratio"] + 0.03, places=3)
        self.assertAlmostEqual(tuned["soft_blur_radius"], base["soft_blur_radius"] + 0.10, places=3)
        self.assertAlmostEqual(tuned["font_scale_bias"], base["font_scale_bias"] - 0.03, places=3)

        blurry_samples = [
            PendingSample("s4", "document", "A", "B", "local", "", "", "style_mismatch", "文字偏糊，而且字偏小"),
        ]
        tuned2, _ = heuristic_tune_local_params("document", blurry_samples, base)
        self.assertAlmostEqual(tuned2["soft_blur_radius"], base["soft_blur_radius"] - 0.10, places=3)
        self.assertAlmostEqual(tuned2["font_scale_bias"], base["font_scale_bias"] + 0.03, places=3)

    def test_legacy_policy_without_local_params_remains_valid(self):
        legacy_baseline = {
            "prompt_template": "兼容旧版基线提示词。",
            "crop_margin_ratio": 0.40,
            "feather_ratio": 0.10,
            "recommended_models": ["qwen-image-edit-plus"],
            "timeout_seconds": 35,
        }
        legacy_candidate = {
            "prompt_template": "更新后的云端提示词。",
            "crop_margin_ratio": 0.45,
            "feather_ratio": 0.12,
            "timeout_seconds": 40,
        }
        sanitized = sanitize_scene_policy(legacy_candidate, legacy_baseline, scene_tag="document")
        self.assertEqual(sanitized["prompt_template"], "更新后的云端提示词。")
        self.assertEqual(sanitized["crop_margin_ratio"], 0.45)
        self.assertNotIn("local_params", sanitized)


if __name__ == "__main__":
    unittest.main()
