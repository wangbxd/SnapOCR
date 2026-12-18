import json
import unittest
from unittest.mock import patch, MagicMock

import auto_tune as tune


class BatchTests(unittest.TestCase):
    def run_batch(self, count=37, lost=0, **options):
        rows = [[str(i), "photo_global", "", "", "ai", "", "", "failed", "", "src", "res", [], count]
                for i in range(count)]
        self.approved = []
        self.commits = []
        self.report = {}
        def execute(sql, **params):
            if "snapocr_claim_learning" in sql or "from public.snapocr_learning q join" in sql:
                return [["photo_global", limit, "token", "base", "revision"]]
            if "returning h.agent" in sql:
                return [["photo"]]
            if "returning q.scene" in sql:
                return [["photo_global"]]
            if "select id::text" in sql:
                return rows
            if "select version," in sql:
                return [["base", "1.0", {"scenes": {}}]]
            if "select version from" in sql:
                return [["base"]]
            if "for update" in sql:
                return [[i] for i in params["ids"][lost:]]
            if "insert into public.snapocr_agent_upgrade_logs" in sql:
                self.report = json.loads(params["diff"])
            if "update public.snapocr_eval_samples" in sql:
                self.approved.extend(params["ids"] if "ids" in params else [params["sid"]])
            if sql in ("rollback", "commit"):
                self.commits.append(sql)
        limit = options.pop("mock_limit", 5)
        with patch("pg8000.native.Connection") as connect:
            connect.return_value.run.side_effect = execute
            return tune.run_auto_tune("postgresql://localhost/test", **options)

    def test_batch_boundary(self):
        result = self.run_batch()
        self.assertEqual(self.approved, list(map(str, range(30))))
        self.assertEqual(self.commits, ["commit"])
        self.assertEqual(result["analysis"], self.report["analysis"])
        info = result["analysis"]["photo_global"]
        self.assertEqual((info["path"], info["remaining"], info["images"]), ("rules", 7, 0))
        self.assertEqual(self.run_batch(31)["consumed_sample_count"], 26)
        self.assertTrue(self.run_batch(dry_run=True)["dry_run"])
        self.assertEqual(self.approved, [])
        self.assertTrue(self.run_batch(2, mock_limit=2)["triggered"])
        self.assertFalse(self.run_batch(8, mock_limit=9)["triggered"])
        self.assertFalse(self.run_batch(4)["triggered"])
        self.assertEqual(self.run_batch(5)["consumed_sample_count"], 5)

    def test_withdrawn_or_concurrent_commit(self):
        for lost in (1, 5):
            self.assertFalse(self.run_batch(5, lost)["triggered"])
            self.assertEqual(self.approved, [])
            self.assertEqual(self.commits, ["rollback"])

    def test_missing_images_and_fallback(self):
        response = MagicMock()
        response.__enter__.return_value.read.return_value = json.dumps({
            "choices": [{"message": {"content": json.dumps({
                **tune.photo_baseline("photo_global"), "used_sample_indexes": [1, 3]
            })}}]
        }).encode()
        for image, expected in [(None, 0), ("data:image/png;base64,AA==", 10)]:
            with patch.object(tune, "download_eval_crop_data_url", return_value=image), \
                 patch.object(tune.urllib.request, "urlopen", return_value=response):
                info = self.run_batch(dashscope_api_key="stub", supabase_url="stub",
                                      supabase_service_role_key="stub")["analysis"]["photo_global"]
                self.assertEqual(info["images"], expected)
                self.assertEqual(info["visual_samples"], expected // 2)
                self.assertEqual(info["path"], "dashscope_vision" if image else "dashscope_text")
                self.assertEqual(info["sample_screening"]["cloud"], {"reviewed": 30, "used": 2, "skipped": 28})
        with patch.object(tune.urllib.request, "urlopen", side_effect=[TimeoutError(), response]):
            info = self.run_batch(dashscope_api_key="stub", dashscope_model="qwen4-max",
                                  deepseek_api_key="stub")["analysis"]["photo_global"]
            self.assertEqual(info["path"], "deepseek_text")
            self.assertEqual(info["images"], 0)

    def test_auto_model_selection_is_used_by_the_worker(self):
        response = MagicMock()
        response.__enter__.return_value.read.return_value = json.dumps({
            "choices": [{"message": {"content": json.dumps({
                **tune.photo_baseline("photo_global"), "used_sample_indexes": [1]
            })}}]
        }).encode()
        with patch.object(tune, "resolve_dashscope_vision_models", return_value=("qwen4-max", "qwen3.7-plus")) as resolve, \
             patch.object(tune.urllib.request, "urlopen", return_value=response) as request:
            info = self.run_batch(dashscope_api_key="stub", dashscope_model=tune.AUTO_DASHSCOPE_VISION)["analysis"]["photo_global"]
            resolve.assert_called_once()
            body = json.loads(request.call_args.args[0].data)
            self.assertEqual(body["model"], "qwen4-max")
            self.assertEqual(info["vlm_model"], "qwen4-max")
            self.assertEqual(info["path"], "dashscope_text")

    def test_all_samples_screened_out_does_not_publish_draft(self):
        response = MagicMock()
        response.__enter__.return_value.read.return_value = json.dumps({
            "choices": [{"message": {"content": json.dumps({"used_sample_indexes": []})}}]
        }).encode()
        with patch.object(tune.urllib.request, "urlopen", return_value=response), \
             patch.object(tune, "_sync_v075_v076_post_commit") as sync:
            result = self.run_batch(5, dashscope_api_key="stub")
        self.assertFalse(result["triggered"])
        self.assertEqual(result["analysis"]["photo_global"]["sample_screening"]["cloud"]["used"], 0)
        self.assertEqual(self.approved, list(map(str, range(5))))
        self.assertEqual(self.commits, ["commit"])
        sync.assert_not_called()

    def test_sample_selection_only_accepts_unique_in_batch_integer_indexes(self):
        samples = [tune.PendingSample("sample", "photo_local", "", "", "local", "", "", "failed", "")]
        for indexes in (None, [True], [1, 1], [0], [2], ["1"]):
            with self.subTest(indexes=indexes), self.assertRaises(ValueError):
                tune.screened_samples({"used_sample_indexes": indexes}, samples, "local", {})
