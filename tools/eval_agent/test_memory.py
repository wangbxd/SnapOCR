import unittest

from memory_attribution import (
    classify_session_turns,
    compose_prompt_with_memories,
    extract_sanitized_memory,
    retrieve_memories_for_prompt,
    sanitize_memory_text,
)
from memory_eval import evaluate_memory_ab


class TestV075Memory(unittest.TestCase):
    def test_packaging_correction_vs_new_request(self):
        # Exact example from docs/AGENT-UPGRADE.md Section 2:
        # Packaging photo: change background -> "恢复绿色标志" is correction;
        # then "再调暖一点" is new_request.
        corr_history = [
            {"step": 1, "operation": "photo_background", "model": "wan2.7-image-pro", "instruction": "把包装背景换成浅灰色"},
            {"step": 2, "operation": "photo_background", "model": "wan2.7-image-pro", "instruction": "恢复绿色标志，不要误删瓶身logo"},
        ]
        corr = classify_session_turns(corr_history, outcome="success")
        self.assertEqual(corr.attribution, "correction")
        self.assertFalse(corr.needs_review)

        new_req_history = corr_history + [
            {"step": 3, "operation": "photo_global", "model": "wan2.7-image-pro", "instruction": "再调暖一点"},
        ]
        new_req = classify_session_turns(new_req_history, outcome="success")
        self.assertEqual(new_req.attribution, "new_request")
        self.assertFalse(new_req.needs_review)

    def test_undo_retry_and_uncertain_attribution(self):
        undo_res = classify_session_turns([
            {"step": 1, "operation": "photo_remove", "instruction": "去掉左下角水印"},
            {"step": 2, "operation": "photo_remove", "instruction": "撤销刚才的修改，恢复原图"},
        ], outcome="success")
        self.assertEqual(undo_res.attribution, "undo")
        self.assertFalse(undo_res.needs_review)

        retry_res = classify_session_turns([
            {"step": 1, "operation": "text_ai", "model": "qwen-image-edit-plus", "instruction": "把数字3556改成3557"},
            {"step": 2, "operation": "text_ai", "model": "doubao-seedream-4-5-251128", "instruction": "把数字3556改成3557"},
        ], outcome="success")
        self.assertEqual(retry_res.attribution, "retry")
        self.assertFalse(retry_res.needs_review)

        uncertain_res = classify_session_turns([
            {"step": 1, "operation": "photo_background", "instruction": "换背景"},
            {"step": 2, "operation": "photo_background", "instruction": "恢复标志顺便再调暖一点"},
        ], outcome="success")
        self.assertEqual(uncertain_res.attribution, "uncertain")
        self.assertTrue(uncertain_res.needs_review)

        vague_res = classify_session_turns([
            {"step": 1, "operation": "photo_replace", "instruction": "把杯子换成陶瓷杯"},
            {"step": 2, "operation": "photo_replace", "instruction": "再改一下"},
        ], outcome="success")
        self.assertEqual(vague_res.attribution, "uncertain")
        self.assertTrue(vague_res.needs_review)

    def test_opt_in_and_pii_sanitization(self):
        corr = classify_session_turns([
            {"step": 1, "operation": "photo_background", "instruction": "换灰色背景"},
            {"step": 2, "operation": "photo_background", "instruction": "恢复绿色标志，联系 13812345678 test@example.com https://evil.test sk-1234567890"},
        ], outcome="success")

        # Legacy / non-opted-in sample MUST NOT be extracted.
        denied = extract_sanitized_memory({
            "scene_tag": "photo_background",
            "allow_memory_reuse": False,
            "outcome": "success",
            "status": "approved",
            "session_history": [],
        }, corr)
        self.assertIsNone(denied)

        # Opted-in sample strips all PII/secrets.
        extracted = extract_sanitized_memory({
            "scene_tag": "photo_background",
            "allow_memory_reuse": True,
            "outcome": "success",
            "status": "approved",
            "style_note": "保留瓶身绿色标志，账号 13812345678 sk-secret999999",
            "session_history": [
                {"step": 1, "operation": "photo_background", "instruction": "换灰色背景"},
                {"step": 2, "operation": "photo_background", "instruction": "恢复绿色标志"},
            ],
        }, corr)
        self.assertIsNotNone(extracted)
        assert extracted is not None
        self.assertNotIn("13812345678", extracted["lesson"])
        self.assertNotIn("sk-secret", extracted["lesson"])
        self.assertNotIn("https://", sanitize_memory_text("visit https://a.b sk-abcdefghij"))

    def test_retrieval_scope_conflict_and_kill_switch(self):
        bank = [
            {
                "id": "m1", "agent": "photo", "scene": "photo_background", "status": "active",
                "scope": "shared_sanitized", "attribution": "correction", "title": "保护标识",
                "trigger_keywords": ["背景", "标志"], "lesson": "更换背景时明确保护瓶身绿色标志与边缘。", "avoid_pitfall": "",
            },
            {
                "id": "m2", "agent": "photo", "scene": "photo_background", "status": "active",
                "scope": "self_only", "owner_user_id": "user-a", "attribution": "correction", "title": "私有",
                "trigger_keywords": ["背景"], "lesson": "仅自己可见经验", "avoid_pitfall": "",
            },
            {
                "id": "m3", "agent": "photo", "scene": "photo_background", "status": "active",
                "scope": "shared_sanitized", "attribution": "correction", "title": "冲突项",
                "trigger_keywords": ["背景"], "lesson": "保留原背景不要更换背景。", "avoid_pitfall": "",
            },
        ]

        # Cross-account isolation & conflict filtering: user-b gets m1 only (not m2 self_only, not m3 conflicting).
        hits, _ = retrieve_memories_for_prompt(
            bank, agent="photo", scene="photo_background",
            user_instruction="把包装换背景为浅灰，保留标志", viewer_user_id="user-b",
        )
        self.assertEqual([h["id"] for h in hits], ["m1"])

        composed = compose_prompt_with_memories("基础策略提示词", "把包装换背景为浅灰", hits)
        self.assertIn("若与当前用户指令冲突以当前用户指令为准", composed)
        self.assertIn("保护瓶身绿色标志", composed)

        # Kill-switch returns empty and keeps base prompt intact.
        off_hits, _ = retrieve_memories_for_prompt(
            bank, agent="photo", scene="photo_background",
            user_instruction="把包装换背景为浅灰", enabled=False,
        )
        self.assertEqual(off_hits, [])
        self.assertEqual(compose_prompt_with_memories("基础策略提示词", "换背景", off_hits), "基础策略提示词")

    def test_memory_ab_benefit_evaluation(self):
        bank = [
            {
                "id": "m_bg", "agent": "photo", "scene": "photo_background", "status": "active",
                "scope": "shared_sanitized", "attribution": "correction", "title": "换背景保护标识",
                "trigger_keywords": ["背景", "包装", "标志"],
                "lesson": "换背景时保护瓶身绿色标志与主体边缘高光。",
                "avoid_pitfall": "避免误擦主体标志",
            },
            {
                "id": "m_rm", "agent": "photo", "scene": "photo_remove", "status": "active",
                "scope": "shared_sanitized", "attribution": "correction", "title": "消除无残影",
                "trigger_keywords": ["消除", "残影"],
                "lesson": "消除目标时同步清理投影与边缘残影并延续纹理。",
                "avoid_pitfall": "",
            },
        ]
        cases = [
            {
                "id": "bg_1", "scene": "photo_background", "instruction": "把包装换背景成浅灰",
                "base_prompt": "保护主体边缘", "required_guard_cues": ["标志"],
                "baseline_first_turn_ok": False, "baseline_correction_turns": 1, "baseline_unintended_edit": True,
            },
            {
                "id": "rm_1", "scene": "photo_remove", "instruction": "消除桌面反光与残影",
                "base_prompt": "清除目标", "required_guard_cues": ["残影", "纹理"],
                "baseline_first_turn_ok": False, "baseline_correction_turns": 2, "baseline_unintended_edit": True,
            },
            {
                "id": "gl_1", "scene": "photo_global", "instruction": "整体调暖一点",
                "base_prompt": "整图精修", "required_guard_cues": [],
                "baseline_first_turn_ok": True, "baseline_correction_turns": 0, "baseline_unintended_edit": False,
            },
        ]
        summary = evaluate_memory_ab("photo", cases, bank)
        self.assertTrue(summary.gate_passed)
        self.assertGreater(summary.on_first_turn_rate, summary.off_first_turn_rate)
        self.assertLess(summary.on_avg_correction_turns, summary.off_avg_correction_turns)
        self.assertLess(summary.on_unintended_edit_rate, summary.off_unintended_edit_rate)
        self.assertLess(summary.max_extra_latency_ms, 50.0)

    def test_v077_structured_ops_and_synonym_recall(self):
        # Structured client operation tags avoid uncertain attribution.
        undo_op = classify_session_turns([
            {"step": 1, "operation": "photo_remove", "instruction": "去掉水印"},
            {"step": 2, "operation": "undo", "instruction": "再改一下"},
        ], outcome="success")
        self.assertEqual(undo_op.attribution, "undo")
        self.assertFalse(undo_op.needs_review)

        retry_op = classify_session_turns([
            {"step": 1, "operation": "text_ai", "instruction": "改数字"},
            {"step": 2, "operation": "retry_switch_model", "instruction": "换模型再试"},
        ], outcome="success")
        self.assertEqual(retry_op.attribution, "retry")
        self.assertFalse(retry_op.needs_review)

        # Synonym expansion: memory extracted from "标志" matches user query saying "商标".
        corr = classify_session_turns([
            {"step": 1, "operation": "photo_background", "instruction": "换背景"},
            {"step": 2, "operation": "photo_background", "instruction": "恢复绿色标志"},
        ], outcome="success")
        extracted = extract_sanitized_memory({
            "scene_tag": "photo_background",
            "allow_memory_reuse": True,
            "outcome": "success",
            "status": "approved",
            "style_note": "保护绿色标志",
            "session_history": [
                {"step": 1, "operation": "photo_background", "instruction": "换背景"},
                {"step": 2, "operation": "photo_background", "instruction": "恢复绿色标志"},
            ],
        }, corr)
        self.assertIsNotNone(extracted)
        assert extracted is not None
        self.assertIn("商标", extracted["trigger_keywords"])
        self.assertIn("logo", extracted["trigger_keywords"])


if __name__ == "__main__":
    unittest.main()
