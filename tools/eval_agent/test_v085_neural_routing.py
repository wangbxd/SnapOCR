from __future__ import annotations

import unittest

from auto_tune import (
    PendingSample,
    default_local_params,
    heuristic_tune_local_params,
    sanitize_local_params,
    should_route_to_neural_inpaint,
)


class TestV085NeuralRouting(unittest.TestCase):
    def test_neural_routing_params_sanitize_clamps_bounds(self):
        cleaned_hi = sanitize_local_params({
            "neural_min_mask_area_ratio": 0.99,
            "neural_min_border_stddev": 120.0,
        }, scene_tag="photo_local")
        self.assertEqual(cleaned_hi["neural_min_mask_area_ratio"], 0.25)
        self.assertEqual(cleaned_hi["neural_min_border_stddev"], 45.0)

        cleaned_lo = sanitize_local_params({
            "neural_min_mask_area_ratio": 0.0001,
            "neural_min_border_stddev": 1.0,
        }, scene_tag="photo_local")
        self.assertEqual(cleaned_lo["neural_min_mask_area_ratio"], 0.005)
        self.assertEqual(cleaned_lo["neural_min_border_stddev"], 10.0)

    def test_heuristic_local_tune_adjusts_neural_routing_on_artifact_or_latency(self):
        base = default_local_params("photo_local")

        # Large-area artifact lowers thresholds so LaMa triggers more readily
        artifact_samples = [
            PendingSample("n1", "photo_local", "", "", "local", "", "", "style_mismatch", "大面积残影，结构断裂"),
        ]
        tuned_more_neural, _ = heuristic_tune_local_params("photo_local", artifact_samples, base)
        self.assertLess(tuned_more_neural["neural_min_mask_area_ratio"], base["neural_min_mask_area_ratio"])
        self.assertLess(tuned_more_neural["neural_min_border_stddev"], base["neural_min_border_stddev"])

        # Latency complaint raises thresholds so fast PatchMatch handles more cases
        slow_samples = [
            PendingSample("n2", "photo_local", "", "", "local", "", "", "style_mismatch", "太慢，有点卡顿"),
        ]
        tuned_faster, _ = heuristic_tune_local_params("photo_local", slow_samples, base)
        self.assertGreater(tuned_faster["neural_min_mask_area_ratio"], base["neural_min_mask_area_ratio"])
        self.assertGreater(tuned_faster["neural_min_border_stddev"], base["neural_min_border_stddev"])

    def test_should_route_to_neural_inpaint_respects_model_availability_and_thresholds(self):
        base = default_local_params("photo_local")
        # Model not installed -> always PatchMatch (False)
        self.assertFalse(should_route_to_neural_inpaint(0.20, 40.0, base, model_installed=False, user_enabled=True))
        # User disabled -> always PatchMatch (False)
        self.assertFalse(should_route_to_neural_inpaint(0.20, 40.0, base, model_installed=True, user_enabled=False))
        # Small smooth mask -> fast PatchMatch (False)
        self.assertFalse(should_route_to_neural_inpaint(0.01, 12.0, base, model_installed=True, user_enabled=True))
        # Large area -> route to LaMa (True)
        self.assertTrue(should_route_to_neural_inpaint(0.05, 12.0, base, model_installed=True, user_enabled=True))
        # High border texture complexity -> route to LaMa (True)
        self.assertTrue(should_route_to_neural_inpaint(0.01, 30.0, base, model_installed=True, user_enabled=True))


if __name__ == "__main__":
    unittest.main()
