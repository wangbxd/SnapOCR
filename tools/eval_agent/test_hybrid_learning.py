import datetime as dt
import unittest

from hybrid_learning import (
    assemble_hybrid_context,
    detect_special_review_trigger,
    evaluate_hybrid_vs_incremental,
    merge_review_triggers,
    plan_global_review,
)


class TestV076HybridLearning(unittest.TestCase):
    def test_acceptance_1_and_2_incremental_counts_and_filtering(self):
        # Acceptance #1: 3 pending new samples + history -> new_sample_count == 3 only;
        # zero new samples with history -> NEVER triggers incremental learning.
        new_samples = [
            {"id": f"new-{i}", "scene_tag": "photo_background", "status": "pending_review"}
            for i in range(3)
        ]
        success_mems = [
            {"id": "s1", "sample_id": "old-1", "agent": "photo", "scene": "photo_background", "status": "active",
             "scope": "shared_sanitized", "allow_memory_reuse": True, "title": "保护绿色标志", "lesson": "换灰色背景时保留瓶身绿色标志"},
            {"id": "s_dup", "sample_id": "old-1", "agent": "photo", "scene": "photo_background", "status": "active",
             "scope": "shared_sanitized", "allow_memory_reuse": True, "title": "重复来源", "lesson": "应被去重"},
            {"id": "s_withdrawn", "sample_id": "old-2", "agent": "photo", "scene": "photo_background", "status": "withdrawn",
             "scope": "shared_sanitized", "allow_memory_reuse": True, "title": "已撤回", "lesson": "不应进入"},
            {"id": "s_private", "sample_id": "old-3", "agent": "photo", "scene": "photo_background", "status": "active",
             "scope": "self_only", "allow_memory_reuse": True, "title": "跨账号未授权", "lesson": "不应进入"},
            {"id": "s_bench", "sample_id": "bench-1", "agent": "photo", "scene": "photo_background", "status": "active",
             "scope": "shared_sanitized", "allow_memory_reuse": True, "is_benchmark": True, "title": "评测集", "lesson": "禁止混入"},
        ]
        failure_mems = [
            {"id": "f1", "sample_id": "old-4", "agent": "photo", "scene": "photo_background", "status": "active",
             "attribution": "correction", "failure_type": "mis_edit", "failure_summary": "换背景误删绿色标志", "guard_rule": "明确保护瓶身绿色标志"},
            {"id": "f_newreq", "sample_id": "old-5", "agent": "photo", "scene": "photo_background", "status": "active",
             "attribution": "new_request", "failure_type": "mis_edit", "failure_summary": "新增需求", "guard_rule": "应被剔除"},
        ]

        ctx = assemble_hybrid_context(
            "photo", "photo_background", "2026.12.5",
            new_samples, success_mems, failure_mems, core_summary=None,
        )
        self.assertTrue(ctx.should_trigger)
        self.assertEqual(ctx.new_sample_count, 3)
        self.assertEqual([r["id"] for r in ctx.success_refs], ["s1"])
        self.assertEqual([r["id"] for r in ctx.failure_refs], ["f1"])
        self.assertIsNone(ctx.core_summary)  # Cold start allowed.

        # History only (0 pending new samples) MUST NOT trigger.
        empty_ctx = assemble_hybrid_context(
            "photo", "photo_background", "2026.12.5",
            [], success_mems, failure_mems,
        )
        self.assertFalse(empty_ctx.should_trigger)
        self.assertEqual(empty_ctx.new_sample_count, 0)

        # Disabling history retrieval falls back cleanly to pure incremental.
        inc_only = assemble_hybrid_context(
            "photo", "photo_background", "2026.12.5",
            new_samples, success_mems, failure_mems, history_enabled=False,
        )
        self.assertTrue(inc_only.should_trigger)
        self.assertEqual(inc_only.success_refs, [])
        self.assertEqual(inc_only.failure_refs, [])

    def test_acceptance_3_special_review_session_dedup_and_cooldown(self):
        now = dt.datetime(2026, 12, 14, 12, 0, tzinfo=dt.timezone.utc)
        # 5 retries inside the SAME session must NOT trigger special review (threshold = 3).
        same_session = [
            {"id": f"r{i}", "sample_id": f"s{i}", "session_key": "sess-A", "agent": "photo",
             "scene": "photo_background", "failure_type": "mis_edit", "attribution": "correction", "created_at": now}
            for i in range(5)
        ]
        triggered, count = detect_special_review_trigger("photo", "photo_background", "mis_edit", same_session, now=now)
        self.assertFalse(triggered)
        self.assertEqual(count, 1)

        # 3 independent sessions trigger special review once; cooldown blocks immediate re-trigger.
        independent = [
            {"id": f"i{i}", "sample_id": f"si{i}", "session_key": f"sess-{i}", "agent": "photo",
             "scene": "photo_background", "failure_type": "mis_edit", "attribution": "correction", "created_at": now}
            for i in range(3)
        ]
        triggered2, count2 = detect_special_review_trigger("photo", "photo_background", "mis_edit", independent, now=now)
        self.assertTrue(triggered2)
        self.assertEqual(count2, 3)

        cooling, _ = detect_special_review_trigger(
            "photo", "photo_background", "mis_edit", independent,
            last_special_at=now - dt.timedelta(hours=2), now=now,
        )
        self.assertFalse(cooling)

    def test_acceptance_4_merge_triggers_and_grouped_global_review(self):
        merged = merge_review_triggers("text", "2026.12.5", [
            {"agent": "text", "mode": "incremental", "trigger_reasons": ["scene_threshold:document"], "target_scenes": ["document"]},
            {"agent": "text", "mode": "global", "trigger_reasons": ["global_threshold_reached"], "target_scenes": ["document", "embossed"]},
            {"agent": "photo", "mode": "special", "trigger_reasons": ["repeat_failure:mis_edit"], "target_scenes": ["photo_background"]},
        ])
        self.assertIsNotNone(merged)
        assert merged is not None
        self.assertEqual(merged.mode, "global")
        self.assertEqual(merged.trigger_reasons, ["scene_threshold:document", "global_threshold_reached"])
        self.assertEqual(merged.target_scenes, ["document", "embossed"])

        plan = plan_global_review("text", [
            {"agent": "text", "scene": "document", "attribution": "correction", "lesson": "保持文档行距"},
            {"agent": "text", "scene": "embossed", "failure_type": "style_mismatch", "guard_rule": "还原浮雕高光"},
        ])
        self.assertEqual(plan["group_count"], 2)
        self.assertEqual(plan["raw_images_sent"], 0)

    def test_acceptance_5_anti_forgetting_gate(self):
        # Case A: Hybrid improves new task AND preserves historical protection -> PASS.
        good_cases = [
            {
                "incremental": {"first_turn_ok": False, "correction_turns": 1, "text_accuracy": 0.90, "unintended_edit": True, "historical_protection": 0.98},
                "hybrid": {"first_turn_ok": True, "correction_turns": 0, "text_accuracy": 0.96, "unintended_edit": False, "historical_protection": 0.98},
            },
        ]
        good = evaluate_hybrid_vs_incremental("photo", good_cases)
        self.assertTrue(good.gate_passed)

        # Case B: New task improves, BUT historical protection regresses -> MUST BLOCK.
        regressed_cases = [
            {
                "incremental": {"first_turn_ok": False, "correction_turns": 2, "text_accuracy": 0.85, "unintended_edit": False, "historical_protection": 0.98},
                "hybrid": {"first_turn_ok": True, "correction_turns": 0, "text_accuracy": 0.98, "unintended_edit": False, "historical_protection": 0.91},
            },
        ]
        blocked = evaluate_hybrid_vs_incremental("photo", regressed_cases)
        self.assertFalse(blocked.gate_passed)
        self.assertIn("historical_protection_regressed", blocked.gate_reasons)


if __name__ == "__main__":
    unittest.main()
