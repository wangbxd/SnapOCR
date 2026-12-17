from __future__ import annotations

import io
import json
import unittest
from unittest.mock import patch

from auto_tune import (
    PendingSample,
    build_multimodal_user_content,
    call_openai_compat_tune_local_params,
    call_openai_compat_tune_scene,
    default_local_params,
    load_historical_context,
)
from check_queue import evaluate_health_alerts, format_health_report_markdown
from local_offline_eval import evaluate_local_params_gate
from memory_eval import compute_memory_confidence_badge


class _FakeConn:
    def run(self, sql: str, **kwargs):
        if "snapocr_core_summaries" in sql:
            return [("保护原图标志与非目标区域。" * 30, ["严禁误改绿色标志", "保持原有光影方向"])]
        if "snapocr_case_memories" in sql:
            return [("换背景时明确保护主体边缘高光。", "避免误擦底部文字")]
        if "snapocr_failure_memories" in sql:
            return [("mis_edit", "换背景误删绿色标志", "必须锁定瓶身绿色标志区域")]
        return []


class _FakeHTTPResponse:
    def __init__(self, payload: dict):
        self._bytes = json.dumps(payload, ensure_ascii=False).encode("utf-8")

    def read(self) -> bytes:
        return self._bytes

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc, tb):
        return False


class TestV082Evolution(unittest.TestCase):
    def test_historical_context_injected_into_vlm_and_local_prompts(self):
        ctx = load_historical_context(_FakeConn(), agent="photo", scene_tag="photo_local")
        self.assertLessEqual(len(ctx["core_summary"]), 400)
        self.assertEqual(len(ctx["protection_rules"]), 2)
        self.assertEqual(len(ctx["success_memories"]), 1)
        self.assertEqual(len(ctx["failure_guards"]), 1)

        samples = [
            PendingSample("s1", "curved_pack", "2026", "2027", "local", "", "", "style_mismatch", "贴纸感强"),
        ]
        blocks, _ = build_multimodal_user_content(
            "curved_pack",
            samples,
            {"prompt_template": "base", "local_params": default_local_params("curved_pack")},
            historical_context=ctx,
        )
        self.assertIn("historical_context", blocks[0]["text"])
        self.assertIn("严禁误改绿色标志", blocks[0]["text"])
        self.assertIn("必须锁定瓶身绿色标志区域", blocks[0]["text"])

        captured_payloads: list[dict] = []

        def fake_urlopen(req, timeout=60):
            body = json.loads(req.data.decode("utf-8"))
            captured_payloads.append(body)
            if "local_params" in body["messages"][0]["content"]:
                reply = {"summary": "调优本地参数", "local_params": default_local_params("curved_pack")}
            else:
                reply = {
                    "summary": "调优云端提示词",
                    "prompt_template": "保护标志并准确替换文字。",
                    "crop_margin_ratio": 0.45,
                    "feather_ratio": 0.12,
                    "timeout_seconds": 40,
                }
            reply["used_sample_indexes"] = [1]
            return _FakeHTTPResponse({"choices": [{"message": {"content": json.dumps(reply, ensure_ascii=False)}}]})

        with patch("urllib.request.urlopen", side_effect=fake_urlopen):
            call_openai_compat_tune_scene(
                scene_tag="curved_pack",
                samples=samples,
                baseline={"prompt_template": "base", "crop_margin_ratio": 0.4, "feather_ratio": 0.1, "timeout_seconds": 35},
                api_key="test-key",
                base_url="https://example.invalid/v1",
                model="qwen-vl-max",
                provider_label="dashscope",
                enable_vision=False,
                historical_context=ctx,
            )
            call_openai_compat_tune_local_params(
                scene_tag="curved_pack",
                samples=samples,
                baseline_local=default_local_params("curved_pack"),
                api_key="test-key",
                base_url="https://example.invalid/v1",
                model="deepseek-chat",
                provider_label="deepseek",
                enable_vision=False,
                historical_context=ctx,
            )

        self.assertEqual(len(captured_payloads), 2)
        for req_body in captured_payloads:
            sys_msg = req_body["messages"][0]["content"]
            usr_msg = req_body["messages"][1]["content"]
            self.assertIn("core_summary", sys_msg)
            self.assertIn("failure_guards", sys_msg)
            self.assertIn("historical_context", usr_msg)
            self.assertIn("必须锁定瓶身绿色标志区域", usr_msg)

    def test_local_offline_gate_blocks_regressed_local_params(self):
        base = default_local_params("curved_pack")
        regressed = dict(base)
        regressed["feather_ratio"] = 0.0
        regressed["patch_search_radius_px"] = 16
        regressed["patch_iterations"] = 1
        regressed["lighting_blend_strength"] = 0.0

        report = evaluate_local_params_gate("curved_pack", base, regressed)
        self.assertFalse(report["gate_passed"])
        self.assertTrue(len(report["reasons"]) >= 2)

        # Also block malformed out-of-bounds / even patch size
        malformed = dict(base)
        malformed["patch_size_px"] = 10
        malformed["feather_ratio"] = 0.9
        report_bad = evaluate_local_params_gate("photo_local", base, malformed)
        self.assertFalse(report_bad["gate_passed"])
        self.assertTrue(any("even_patch_size" in r for r in report_bad["reasons"]))
        self.assertTrue(any("out_of_bounds:feather_ratio" in r for r in report_bad["reasons"]))

    def test_local_offline_gate_passes_valid_local_params(self):
        base = default_local_params("curved_pack")
        improved = dict(base)
        improved["patch_search_radius_px"] = 64
        improved["feather_ratio"] = 0.20
        improved["lighting_blend_strength"] = 0.78

        report = evaluate_local_params_gate("curved_pack", base, improved)
        self.assertTrue(report["gate_passed"], msg=str(report["reasons"]))
        self.assertEqual(report["reasons"], [])
        self.assertEqual(len(report["cases"]), 4)
        for c in report["cases"]:
            self.assertGreaterEqual(c["non_target_ssim"], 0.999)
            self.assertTrue(c["passed"])

    def test_health_report_flags_review_stuck_and_repeated_rules_fallback(self):
        slots = [
            {"scene": "document", "agent": "text", "state": "waiting", "threshold": 5, "failures": 0, "pending": 2},
            {"scene": "photo_local", "agent": "photo", "state": "review", "threshold": 5, "failures": 2, "pending": 6},
        ]
        recent_logs = [
            {"candidate_version": "2026.12.3", "diff_json": {"analysis": {"document": {"path": "rules"}}}},
            {"candidate_version": "2026.12.2", "diff_json": {"analysis": {"photo_local": {"path": "rules"}}}},
            {"candidate_version": "2026.12.1", "diff_json": {"analysis": {"signage": {"path": "rules"}}}},
        ]
        stale_drafts = [{"agent": "photo", "version": "2026.12.3", "age_days": 9.5}]

        ev = evaluate_health_alerts(slots, recent_logs, stale_drafts)
        self.assertFalse(ev["healthy"])
        self.assertTrue(ev["critical"])
        codes = {a["code"] for a in ev["alerts"]}
        self.assertIn("scene_in_review", codes)
        self.assertIn("repeated_rules_fallback", codes)
        self.assertIn("stale_draft", codes)

        md = format_health_report_markdown(slots, ev, stale_drafts)
        self.assertIn("photo_local", md)
        self.assertIn("scene_in_review", md)
        self.assertIn("repeated_rules_fallback", md)

        # Healthy snapshot has no alerts
        healthy_slots = [
            {"scene": "document", "agent": "text", "state": "waiting", "threshold": 5, "failures": 0, "pending": 1},
            {"scene": "photo_local", "agent": "photo", "state": "queued", "threshold": 5, "failures": 0, "pending": 5},
        ]
        healthy_logs = [
            {"candidate_version": "2026.12.4", "diff_json": {"analysis": {"document": {"path": "dashscope_vision"}}}},
            {"candidate_version": "2026.12.3", "diff_json": {"analysis": {"photo_local": {"path": "rules"}}}},
            {"candidate_version": "2026.12.2", "diff_json": {"analysis": {"signage": {"path": "rules"}}}},
        ]
        ev_ok = evaluate_health_alerts(healthy_slots, healthy_logs, [])
        self.assertTrue(ev_ok["healthy"])
        self.assertFalse(ev_ok["critical"])

    def test_memory_confidence_badge_rates_high_and_sparse_memories(self):
        strong = {
            "agent": "photo",
            "scene": "photo_background",
            "trigger_keywords": ["背景", "标志"],
            "lesson": "换背景时明确保护主体绿色标志与底部边缘高光。",
            "avoid_pitfall": "避免误擦商标",
        }
        res_strong = compute_memory_confidence_badge(strong, attribution_confidence=0.9)
        self.assertEqual(res_strong["badge"], "高置信")
        self.assertTrue(res_strong["ab_gain"])

        sparse = {
            "agent": "text",
            "scene": "document",
            "trigger_keywords": [],
            "lesson": "保持一致",
            "avoid_pitfall": "",
        }
        res_sparse = compute_memory_confidence_badge(sparse, attribution_confidence=0.2)
        self.assertNotEqual(res_sparse["badge"], "高置信")


if __name__ == "__main__":
    unittest.main()
