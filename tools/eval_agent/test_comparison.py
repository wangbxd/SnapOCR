import hashlib
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import MagicMock, patch

from PIL import Image

import comparison
from make_comparison_fixtures import create


def make_pack(folder, agent="photo"):
    cases = []
    for index, scene in enumerate(sorted(comparison.SCENES[agent])):
        for num in range(3):
            sample = f"{scene}-{num}"
            image = Image.new("RGB", (128, 128), (index * 34 + num, 45, 74))
            path = folder / f"{sample}.png"
            path.write_bytes(comparison.png(image))
            cases.append(dict(id=sample, scene=scene, image=path.name,
                              sha256=hashlib.sha256(path.read_bytes()).hexdigest(),
                              instruction="Remove the selected object", selection=[40, 40, 80, 80],
                              protected=[[0, 0, 18, 18]], before="OLD", target="NEW", ocr_lang="eng"))
    manifest = json.dumps(dict(agent=agent, version="synthetic-v1", cases=cases)).encode()
    digest = hashlib.sha256(manifest).hexdigest()
    (folder / f"{digest}.json").write_bytes(manifest)
    return digest


class ComparisonTests(unittest.TestCase):
    def test_pack_hash_and_three_per_scene(self):
        with tempfile.TemporaryDirectory() as folder:
            folder = Path(folder)
            digest = make_pack(folder)
            path = folder / f"{digest}.json"
            label, cases = comparison.load_pack(path, "photo", digest)
            self.assertEqual(label, "synthetic-v1")
            self.assertEqual(len(cases), 12)
            with self.assertRaisesRegex(ValueError, "hash mismatch"):
                comparison.load_pack(path, "photo", "0" * 64)
            fixture = folder / cases[0]["image"]
            fixture.write_bytes(b"corrupt")
            with self.assertRaisesRegex(ValueError, "Input hash mismatch"):
                comparison.load_pack(path, "photo", digest)

    def test_authorized_synthetic_benchmark_has_all_production_scenes(self):
        with tempfile.TemporaryDirectory() as folder:
            folder = Path(folder)
            for agent, digest in create(folder).items():
                _, cases = comparison.load_pack(folder / f"{digest}.json", agent, digest)
                self.assertEqual(len(cases), 3 * len(comparison.SCENES[agent]))
                for case in cases:
                    image, _, prompt, *_ = comparison.prepare(case, {})
                    self.assertEqual(image.size, (comparison.SIDE, comparison.SIDE))
                    self.assertIn(case["instruction"], prompt)

    def test_automatic_pack_generates_and_checks_a_stable_manifest(self):
        cfg = dict(agent="photo", automatic_fixture=True, manifest_sha=comparison.UNASSIGNED_MANIFEST)
        digest, _, cases = comparison.prepare_comparison_pack(None, cfg)
        self.assertEqual({case["scene"] for case in cases}, comparison.SCENES["photo"])
        cfg["manifest_sha"] = digest
        self.assertEqual(comparison.prepare_comparison_pack(None, cfg)[0], digest)
        cfg["manifest_sha"] = "a" * 64
        with self.assertRaisesRegex(ValueError, "pinned benchmark"):
            comparison.prepare_comparison_pack(None, cfg)

    def test_cloud_comparison_rejects_on_device_policy_changes(self):
        baseline = {"scenes": {"photo_remove": {"prompt_template": "keep the label"}}}
        cloud = {"scenes": {"photo_remove": {"prompt_template": "keep the shadow"}}}
        self.assertFalse(comparison.has_local_policy_changes(baseline, cloud))
        local = {"scenes": {"photo_local": {"local_params": {"patch_iterations": 4}}}}
        self.assertTrue(comparison.has_local_policy_changes(baseline, local))
        for key in ("ocr_params", "doc_params"):
            self.assertTrue(comparison.has_local_policy_changes(baseline, {**baseline, key: {}}))

    def test_prompt_and_render_use_the_policy_but_input_fixture_stays_fixed(self):
        with tempfile.TemporaryDirectory() as folder:
            folder = Path(folder)
            digest = make_pack(folder, "text")
            _, cases = comparison.load_pack(folder / f"{digest}.json", "text", digest)
            item = next(case for case in cases if case["scene"] == "document")
            old = comparison.prepare(item, {})
            new = comparison.prepare(item, {"scenes": {"document": {
                "prompt_template": "Use equal weight", "crop_margin_ratio": .75, "feather_ratio": .20
            }}})
            self.assertNotEqual(old[3], new[3])
            self.assertGreater(new[-1], old[-1])
            self.assertIn("Use equal weight", new[2])
            self.assertEqual(old[0].size, new[0].size)
            self.assertEqual(old[5], new[5])
            output = comparison.restore(item, new, Image.new("RGB", new[0].size, "red"))
            self.assertEqual(output.getpixel((0, 0)), item["source"].getpixel((0, 0)))
            self.assertGreater(output.getpixel((60, 60))[0], 200)

    def test_protection_and_ocr_regressions(self):
        stable = dict(ssim=1.0, mae=0.0, ocr=1.0, style="match")
        self.assertFalse(comparison.regressed(stable, stable))
        self.assertTrue(comparison.regressed(stable, dict(stable, ssim=.97)))
        self.assertTrue(comparison.regressed(stable, dict(stable, ocr=.90)))
        self.assertTrue(comparison.regressed(stable, dict(stable, style="undetermined")))
        self.assertFalse(comparison.regressed(dict(ssim=None, ocr=None, style=None), dict(ssim=None, ocr=None, style=None)))

    def test_dashscope_submits_once_then_polls_saved_task_and_downloads_without_key(self):
        preparation = (Image.new("RGB", (32, 32)), None, "synthetic", None)
        task = "0385dc79-5ff8-4d82-bcb6-691f4256a72c"
        url = "https://dashscope-result-bj.oss-cn-beijing.aliyuncs.com/generated.png?signature=test"
        submitted = dict(request_id="request-1", output=dict(task_status="PENDING", task_id=task))
        succeeded = dict(output=dict(task_status="SUCCEEDED", choices=[{"message": {"content": [{"image": url}]}}]),
                         usage={"image_count": 1})
        acknowledgements = []
        with patch.object(comparison, "read_response", side_effect=[
            json.dumps(submitted).encode(), json.dumps(succeeded).encode()
        ]) as request, patch.object(comparison.time, "sleep"), patch.object(comparison, "build_opener") as opener:
            response = opener.return_value.open.return_value.__enter__.return_value
            response.status = 200
            response.read.return_value = b"fake-png"
            content, usage = comparison.dashscope_edit("test-key", comparison.DASHSCOPE_HOST, 15,
                                                       preparation, "fixed-case", lambda *row: acknowledgements.append(row))
            self.assertEqual((content, usage), (b"fake-png", {"image_count": 1}))
        self.assertEqual(acknowledgements, [("request-1", task)])
        submit, poll = [call.args[1] for call in request.call_args_list]
        download = opener.return_value.open.call_args.args[0]
        self.assertEqual(submit.get_method(), "POST")
        self.assertTrue(submit.full_url.endswith("/image-generation/generation"))
        self.assertEqual(submit.get_header("X-dashscope-async"), "enable")
        body = json.loads(submit.data)
        self.assertEqual(body["model"], "wan2.7-image-pro")
        self.assertEqual(body["parameters"]["size"], "1024*1024")
        self.assertEqual(body["parameters"]["n"], 1)
        self.assertEqual(poll.get_method(), "GET")
        self.assertTrue(poll.full_url.endswith("/tasks/" + task))
        self.assertEqual(download.full_url, url)
        self.assertIsNone(download.get_header("Authorization"))

    def test_oss_download_resumes_from_last_completed_byte_after_timeout(self):
        def partial(span, data):
            wrapper = MagicMock()
            response = wrapper.__enter__.return_value
            response.status = 206
            response.headers = {"Content-Range": span, "ETag": "same-blob"}
            response.read.return_value = data
            return wrapper
        opener = MagicMock()
        opener.open.side_effect = [partial("bytes 0-2/6", b"abc"), TimeoutError(),
                                   partial("bytes 3-5/6", b"def")]
        data = comparison.read_oss_image(opener, "https://oss.example.invalid/result", float("inf"))
        self.assertEqual(data, b"abcdef")
        requests = [call.args[0] for call in opener.open.call_args_list]
        self.assertTrue(requests[0].get_header("Range").startswith("bytes=0-"))
        self.assertTrue(all(req.get_header("Range").startswith("bytes=3-") for req in requests[1:]))

    def test_dashscope_poll_failure_retains_task_id_without_second_submit(self):
        preparation = (Image.new("RGB", (32, 32)), None, "synthetic", None)
        task = "0385dc79-5ff8-4d82-bcb6-691f4256a72c"
        submitted = dict(request_id="request-1", output=dict(task_status="PENDING", task_id=task))
        acknowledgements = []
        with patch.object(comparison, "read_response", side_effect=[
            json.dumps(submitted).encode(), TimeoutError(), TimeoutError(), TimeoutError()
        ]) as request, patch.object(comparison.time, "sleep"):
            with self.assertRaises(TimeoutError):
                comparison.dashscope_edit("test-key", comparison.DASHSCOPE_HOST, 15, preparation, "fixed-case",
                                          lambda *row: acknowledgements.append(row))
        self.assertEqual(acknowledgements, [("request-1", task)])
        self.assertEqual([call.args[1].get_method() for call in request.call_args_list], ["POST", "GET", "GET", "GET"])


if __name__ == "__main__":
    unittest.main()
