from __future__ import annotations

import io
import urllib.error
import unittest
from unittest.mock import MagicMock, patch

from auto_tune import IncompleteVisualPairs, PendingSample, call_openai_compat_tune_local_params, download_eval_crop_data_url, sanitize_local_params
from replay_local_draft import ReplayError, replay_local_draft


class ReplayTests(unittest.TestCase):
    def exercise(self, passed, sample_rows=3):
        conn = MagicMock()
        calls = []
        baseline = sanitize_local_params(None, None, scene_tag="photo_local")
        policy = {"scenes": {"photo_local": {"local_params": baseline}}}
        samples = [[str(i), "photo_local", "", "", "local", "", "", "failed", "",
                    f"before-{i}", f"after-{i}", []] for i in range(sample_rows)]

        def execute(sql, **values):
            calls.append((" ".join(sql.split()), values))
            if "pg_try_advisory_xact_lock" in sql:
                return [[True]]
            if "trigger_source='manual_visual_replay'" in sql:
                return []
            if "join public.snapocr_agent_heads" in sql:
                return [["base", 3, "2026-12-18", "revision"]]
            if "coalesce(session_history" in sql:
                return samples
            if "select min_client_version" in sql:
                return [["1.0.0", policy]]
            if "select id from" in sql and "for update" in sql:
                return [[r[0]] for r in samples]
            if "select agent from" in sql:
                return [["photo"]]
            if "select version from" in sql:
                return [["base"]]
            return []

        conn.run.side_effect = execute
        params = dict(baseline, patch_iterations=4)

        def tune(*args, **kwargs):
            kwargs["evidence"].update(vlm_model="qwen4-max", images=6,
                                       sample_screening={"local": {"reviewed": 3, "used": 3, "skipped": 0}})
            return params, "synthetic"

        runtime = {"vlm_enabled": True, "vlm_api_key": "fake", "vlm_base_url": "https://dashscope.aliyuncs.com/compatible-mode/v1",
                   "vlm_model": "qwen4-max"}
        with patch("replay_local_draft.load_backend_ai_runtime", return_value=runtime), \
             patch("replay_local_draft.load_historical_context", return_value={}), \
             patch("replay_local_draft.call_visual_model", side_effect=tune) as model, \
             patch("replay_local_draft.evaluate_local_params_gate", return_value={"gate_passed": passed, "reasons": []}):
            if sample_rows != 3:
                with self.assertRaises(ReplayError):
                    replay_local_draft(conn, "old-draft", "https://storage.test", "fake", "fake")
                model.assert_not_called()
                return None, calls
            result = replay_local_draft(conn, "old-draft", "https://storage.test", "fake", "fake")
            self.assertTrue(model.call_args.kwargs["require_complete_pairs"])
            return result, calls

    def test_failed_gate_keeps_old_head_and_does_not_count_contributions_again(self):
        result, calls = self.exercise(False)
        self.assertEqual(result["status"], "replay_blocked")
        self.assertFalse(any("update public.snapocr_agent_heads" in sql for sql, _ in calls))
        self.assertFalse(any("update public.snapocr_eval_samples" in sql for sql, _ in calls))
        log = next(sql for sql, _ in calls if "insert into public.snapocr_agent_upgrade_logs" in sql)
        self.assertIn("array['photo_local']::text[],0", log)

    def test_passed_gate_replaces_only_draft_and_keeps_sample_states(self):
        result, calls = self.exercise(True)
        self.assertEqual(result["status"], "replay_published_draft")
        self.assertTrue(any("insert into public.snapocr_agent_policies" in sql for sql, _ in calls))
        self.assertTrue(any("update public.snapocr_agent_heads set draft=" in sql for sql, _ in calls))
        self.assertFalse(any("update public.snapocr_eval_samples" in sql for sql, _ in calls))

    def test_ambiguous_membership_stops_before_model_billing(self):
        self.exercise(True, sample_rows=4)

    def test_private_storage_download_uses_correct_auth_for_both_key_types(self):
        for key, bearer in (("sb_secret_example", False), ("legacy.jwt.token", True)):
            with self.subTest(key_type=bearer):
                response = MagicMock()
                response.__enter__.return_value = response
                response.read.return_value = b"image"
                response.headers.get.return_value = "image/jpeg"
                with patch("auto_tune.urllib.request.urlopen", return_value=response) as fetch:
                    data = download_eval_crop_data_url("https://storage.test", key, "sample/a.jpg", require_image=True)
                request = fetch.call_args.args[0]
                self.assertIn("/object/authenticated/eval-samples/", request.full_url)
                self.assertEqual(request.get_header("Apikey"), key)
                self.assertEqual(request.has_header("Authorization"), bearer)
                self.assertTrue(data.startswith("data:image/jpeg;base64,"))
        error = urllib.error.HTTPError("https://storage.test", 401, "unauthorized", {}, io.BytesIO(b"private"))
        with patch("auto_tune.urllib.request.urlopen", side_effect=error):
            with self.assertRaisesRegex(IncompleteVisualPairs, "HTTP 401"):
                download_eval_crop_data_url("https://storage.test", "fake", "source", require_image=True)

    def test_incomplete_images_block_replay_before_provider_call(self):
        sample = PendingSample("1", "photo_local", "", "", "local", "", "", "failed", "",
                               source_crop_path="source", result_crop_path="result")
        baseline = sanitize_local_params(None, None, scene_tag="photo_local")
        with patch("auto_tune.download_eval_crop_data_url", return_value=None), \
             patch("auto_tune.urllib.request.urlopen") as request:
            with self.assertRaises(IncompleteVisualPairs):
                call_openai_compat_tune_local_params(
                    "photo_local", [sample], baseline, "fake", "https://dashscope.aliyuncs.com/compatible-mode/v1",
                    "qwen4-max", "dashscope", "https://storage.test", "fake", require_complete_pairs=True)
            request.assert_not_called()


if __name__ == "__main__":
    unittest.main()
