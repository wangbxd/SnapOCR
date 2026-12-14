import base64
import hashlib
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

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

    def test_missing_billing_breakdown_is_not_zero_cost(self):
        self.assertEqual(comparison.estimate_usage({"usage": {"output_tokens": 20}}), ({"output_tokens": 20}, None))
        usage = {"input_tokens": 15, "input_tokens_details": {"image_tokens": 10, "text_tokens": 5}, "output_tokens": 20}
        self.assertEqual(comparison.estimate_usage({"usage": usage})[1], 705)

    def test_provider_uses_single_request_and_pinned_parameters(self):
        prepared = (Image.new("RGB", (32, 32)), Image.new("RGBA", (32, 32)), "synthetic", None)
        with patch.object(comparison, "build_opener") as build:
            requestor = build.return_value
            response = requestor.open.return_value.__enter__.return_value
            response.headers = {"x-request-id": "test"}
            payload = {"data": [{"b64_json": base64.b64encode(b"test").decode()}]}
            response.read1.side_effect = [json.dumps(payload).encode(), b""]
            self.assertEqual(comparison.openai_edit("synthetic-key", 15, prepared, "fixture-request"), ("test", payload))
            requestor.open.assert_called_once()
            request = requestor.open.call_args.args[0]
            self.assertEqual(request.full_url, "https://api.openai.com/v1/images/edits")
            self.assertEqual(request.get_header("X-client-request-id"), "fixture-request")
            for value in (comparison.MODEL, "1024x1024", 'name="mask"', 'name="n"\r\n\r\n1'):
                self.assertIn(value.encode(), request.data)


if __name__ == "__main__":
    unittest.main()
