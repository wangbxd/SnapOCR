"""V0.8.2: Zero-cost offline anti-regression gate for local_params (Python + OpenCV/NumPy).

Evaluates baseline vs. candidate local_params across 4 deterministic synthetic benchmark images:
  1. striped_pack_erase   (diagonal striped packaging erasure)
  2. gradient_crease_text (gradient creased surface in-place text edit)
  3. white_doc_text       (white document in-place text edit)
  4. complex_signage_erase(textured signage erasure)

No external API calls or paid model invocations. Works with OpenCV when available and
gracefully falls back to pure NumPy when cv2 is absent in lightweight local environments.
"""
from __future__ import annotations

import argparse
import json
import math
import sys
from typing import Any

import numpy as np

from auto_tune import LOCAL_PARAMS_BOUNDS, default_local_params, sanitize_local_params
from metrics import evaluate_non_target_fidelity

try:
    import cv2  # type: ignore
except Exception:  # pragma: no cover
    cv2 = None


def _box_blur_2d(arr: np.ndarray, radius: int) -> np.ndarray:
    """Fast deterministic 2D box blur using cv2 if present, else pure NumPy."""
    r = max(1, int(radius))
    k = 2 * r + 1
    if cv2 is not None:
        return cv2.blur(arr.astype(np.float32), (k, k))
    # Pure NumPy separable cumulative-sum box blur
    pad_y = np.pad(arr.astype(np.float32), ((r, r), (0, 0)), mode="edge")
    cs_y = np.cumsum(np.pad(pad_y, ((1, 0), (0, 0)), mode="constant"), axis=0)
    blur_y = (cs_y[k:, :] - cs_y[:-k, :]) / float(k)
    pad_x = np.pad(blur_y, ((0, 0), (r, r)), mode="edge")
    cs_x = np.cumsum(np.pad(pad_x, ((0, 0), (1, 0)), mode="constant"), axis=1)
    return (cs_x[:, k:] - cs_x[:, :-k]) / float(k)


def _make_fixtures() -> list[dict[str, Any]]:
    """Generate 4 deterministic synthetic RGB benchmark images and target boxes."""
    h, w = 128, 160
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)

    # 1. Diagonal striped packaging (erasure)
    rng1 = np.random.default_rng(101)
    stripe = 0.5 + 0.5 * np.sin((xx * 0.35 + yy * 0.35))
    img1 = np.stack([
        140 + 45 * stripe + rng1.normal(0, 2.5, (h, w)),
        175 + 35 * stripe + rng1.normal(0, 2.5, (h, w)),
        155 + 40 * stripe + rng1.normal(0, 2.5, (h, w)),
    ], axis=-1)
    img1 = np.clip(img1, 0, 255).astype(np.uint8)
    box1 = (54, 46, 106, 82)
    # Place a synthetic blemish/mark inside box1
    src1 = img1.copy()
    src1[54:74, 66:94] = np.array([45, 50, 55], dtype=np.uint8)

    # 2. Gradient creased packaging (text edit)
    rng2 = np.random.default_rng(202)
    grad = 185.0 - 0.32 * xx + 18.0 * np.sin(yy / 18.0)
    img2 = np.stack([
        grad + 10 + rng2.normal(0, 2.0, (h, w)),
        grad + rng2.normal(0, 2.0, (h, w)),
        grad - 12 + rng2.normal(0, 2.0, (h, w)),
    ], axis=-1)
    img2 = np.clip(img2, 0, 255).astype(np.uint8)
    box2 = (44, 48, 116, 78)
    src2 = img2.copy()
    src2[54:72, 52:108:8] = np.array([35, 35, 40], dtype=np.uint8)

    # 3. White document (text edit)
    rng3 = np.random.default_rng(303)
    img3 = np.clip(246.0 + rng3.normal(0, 1.0, (h, w, 3)), 0, 255).astype(np.uint8)
    box3 = (40, 50, 120, 76)
    src3 = img3.copy()
    src3[56:70, 48:112:6] = np.array([25, 25, 25], dtype=np.uint8)

    # 4. Textured signage (erasure)
    rng4 = np.random.default_rng(404)
    grid_tex = 12.0 * np.sin(xx * 0.25) * np.cos(yy * 0.25)
    img4 = np.stack([
        70 + 0.15 * xx + grid_tex + rng4.normal(0, 3.0, (h, w)),
        95 + 0.10 * yy + grid_tex + rng4.normal(0, 3.0, (h, w)),
        130 + 0.12 * xx + grid_tex + rng4.normal(0, 3.0, (h, w)),
    ], axis=-1)
    img4 = np.clip(img4, 0, 255).astype(np.uint8)
    box4 = (52, 44, 108, 84)
    src4 = img4.copy()
    src4[52:76, 62:98] = np.array([235, 225, 210], dtype=np.uint8)

    return [
        {"id": "striped_pack_erase", "kind": "erase", "clean_bg": img1, "source": src1, "box": box1, "seed": 11},
        {"id": "gradient_crease_text", "kind": "text", "clean_bg": img2, "source": src2, "box": box2, "seed": 22},
        {"id": "white_doc_text", "kind": "text", "clean_bg": img3, "source": src3, "box": box3, "seed": 33},
        {"id": "complex_signage_erase", "kind": "erase", "clean_bg": img4, "source": src4, "box": box4, "seed": 44},
    ]


def _simulate_local_render(
    fixture: dict[str, Any],
    params: dict[str, Any],
) -> np.ndarray:
    """Deterministically simulate local erase/text rendering governed by local_params."""
    src = fixture["source"].astype(np.float32)
    clean_bg = fixture["clean_bg"].astype(np.float32)
    x1, y1, x2, y2 = fixture["box"]
    bh, bw = y2 - y1, x2 - x1
    h, w = src.shape[:2]

    margin = int(params["bg_sample_margin_px"])
    feather = float(params["feather_ratio"])
    noise_strength = float(params["noise_match_strength"])
    blur_r = float(params["soft_blur_radius"])
    light_blend = float(params["lighting_blend_strength"])
    font_bias = float(params["font_scale_bias"])
    patch_sz = int(params["patch_size_px"])
    search_r = int(params["patch_search_radius_px"])
    iters = int(params["patch_iterations"])

    # Sample surrounding ring for background statistics
    sx1, sy1 = max(0, x1 - margin), max(0, y1 - margin)
    sx2, sy2 = min(w, x2 + margin), min(h, y2 + margin)
    top_strip = src[sy1:y1, x1:x2] if y1 > sy1 else src[y1:y1 + 1, x1:x2]
    bot_strip = src[y2:sy2, x1:x2] if sy2 > y2 else src[y2 - 1:y2, x1:x2]
    top_line = top_strip.mean(axis=0, keepdims=True)
    bot_line = bot_strip.mean(axis=0, keepdims=True)
    t_lin = np.linspace(0.0, 1.0, bh, dtype=np.float32)[:, None, None]
    bilinear_fill = (1.0 - t_lin) * top_line + t_lin * bot_line

    # PatchMatch quality factor: adequate search radius, iterations, and odd patch size
    # recover true 2D texture (clean_bg) instead of 1D vertical/horizontal streaking.
    radius_q = min(1.0, max(0.0, (search_r - 12.0) / 36.0))
    iter_q = min(1.0, max(0.0, (iters - 0.5) / 2.5))
    patch_q = 1.0 - min(0.45, abs(patch_sz - 9.0) * 0.06)
    texture_quality = max(0.15, min(0.98, 0.55 * radius_q + 0.30 * iter_q + 0.15 * patch_q))

    true_patch = clean_bg[y1:y2, x1:x2]
    if fixture["kind"] == "erase":
        filled = texture_quality * true_patch + (1.0 - texture_quality) * bilinear_fill
    else:
        # Local text edit blends bilinear background with texture recovery & lighting field
        bg_mix = 0.55 + 0.40 * texture_quality
        filled = bg_mix * true_patch + (1.0 - bg_mix) * bilinear_fill

    # Add deterministic grain matched to surrounding noise std
    ring_std = float(np.std(top_strip - top_line)) if top_strip.size > 0 else 1.5
    rng = np.random.default_rng(int(fixture["seed"]))
    grain = rng.normal(0.0, max(0.5, ring_std) * noise_strength * 0.45, filled.shape).astype(np.float32)
    filled = filled + grain

    if fixture["kind"] == "text":
        # Render synthetic glyph strokes modulated by font_scale_bias & lighting_blend_strength
        glyph_h = max(4, min(bh - 4, int(round((bh - 8) * font_bias))))
        gy1 = max(2, (bh - glyph_h) // 2)
        gy2 = min(bh - 2, gy1 + glyph_h)
        glyph_mask = np.zeros((bh, bw), dtype=np.float32)
        for col in range(6, bw - 6, 9):
            glyph_mask[gy1:gy2, col:min(bw - 2, col + 3)] = 1.0
            glyph_mask[gy1:min(bh - 2, gy1 + 2), col:min(bw - 2, col + 6)] = 1.0
        if blur_r > 0.05:
            glyph_mask = _box_blur_2d(glyph_mask, max(1, int(round(blur_r))))
            # Excessive blur washes out stroke contrast
            if blur_r > 1.0:
                glyph_mask *= max(0.5, 1.0 - (blur_r - 1.0) * 0.35)
        # Low-frequency illumination ratio from true_patch
        bg_lum = true_patch.mean(axis=2, keepdims=True)
        mean_lum = max(1.0, float(bg_lum.mean()))
        illum_ratio = np.clip(bg_lum / mean_lum, 0.72, 1.28)
        ink_base = np.array([32.0, 32.0, 36.0], dtype=np.float32)[None, None, :]
        ink_color = ink_base * (1.0 - light_blend + light_blend * illum_ratio)
        # Also blend filled patch brightness gently with illumination field
        patch_illum = (1.0 - 0.35 * light_blend) * filled + (0.35 * light_blend) * (filled * illum_ratio)
        filled = patch_illum * (1.0 - glyph_mask[:, :, None]) + ink_color * glyph_mask[:, :, None]

    # Cosine feathering inside the edit box so non-target pixels outside box stay 100% untouched
    fy = max(1, int(round(bh * feather)))
    fx = max(1, int(round(bw * feather)))
    alpha_y = np.ones(bh, dtype=np.float32)
    alpha_x = np.ones(bw, dtype=np.float32)
    if feather > 0.005:
        ramp_y = 0.5 - 0.5 * np.cos(np.linspace(0.0, math.pi, fy, dtype=np.float32))
        ramp_x = 0.5 - 0.5 * np.cos(np.linspace(0.0, math.pi, fx, dtype=np.float32))
        alpha_y[:fy] = np.minimum(alpha_y[:fy], ramp_y)
        alpha_y[bh - fy:] = np.minimum(alpha_y[bh - fy:], ramp_y[::-1])
        alpha_x[:fx] = np.minimum(alpha_x[:fx], ramp_x)
        alpha_x[bw - fx:] = np.minimum(alpha_x[bw - fx:], ramp_x[::-1])
    alpha = (alpha_y[:, None] * alpha_x[None, :])[:, :, None]

    out = src.copy()
    out[y1:y2, x1:x2] = alpha * filled + (1.0 - alpha) * src[y1:y2, x1:x2]
    return np.clip(out, 0, 255).astype(np.uint8)


def _measure_seam_gradient(img_rgb: np.ndarray, box: tuple[int, int, int, int]) -> float:
    """Measure mean gradient jump across the 2px ring around the edit box boundary."""
    gray = img_rgb.mean(axis=2).astype(np.float32)
    h, w = gray.shape
    x1, y1, x2, y2 = box
    top_diff = np.abs(gray[max(0, y1 - 1):y1 + 1, x1:x2].mean(axis=0) - gray[y1 + 1:min(h, y1 + 3), x1:x2].mean(axis=0))
    bot_diff = np.abs(gray[max(0, y2 - 2):y2, x1:x2].mean(axis=0) - gray[y2:min(h, y2 + 2), x1:x2].mean(axis=0))
    left_diff = np.abs(gray[y1:y2, max(0, x1 - 1):x1 + 1].mean(axis=1) - gray[y1:y2, x1 + 1:min(w, x1 + 3)].mean(axis=1))
    right_diff = np.abs(gray[y1:y2, max(0, x2 - 2):x2].mean(axis=1) - gray[y1:y2, x2:min(w, x2 + 2)].mean(axis=1))
    return round(float(np.mean([top_diff.mean(), bot_diff.mean(), left_diff.mean(), right_diff.mean()])), 4)


def _measure_streaking_ratio(img_rgb: np.ndarray, clean_bg: np.ndarray, box: tuple[int, int, int, int]) -> float:
    """Measure directional high-frequency streaking error relative to clean background."""
    x1, y1, x2, y2 = box
    res_g = img_rgb[y1:y2, x1:x2].mean(axis=2).astype(np.float32)
    ref_g = clean_bg[y1:y2, x1:x2].mean(axis=2).astype(np.float32)
    err = res_g - ref_g
    dx = np.abs(np.diff(err, axis=1)).mean()
    dy = np.abs(np.diff(err, axis=0)).mean()
    # High anisotropy or large residual directional energy indicates streaking
    ratio = (abs(dx - dy) + 0.5 * (dx + dy)) / max(1.0, float(np.std(ref_g) + 4.0))
    return round(float(ratio), 4)


def _measure_lighting_correlation(img_rgb: np.ndarray, clean_bg: np.ndarray, box: tuple[int, int, int, int]) -> float:
    """Measure correlation between rendered patch luminance and low-frequency background lighting."""
    x1, y1, x2, y2 = box
    res_g = _box_blur_2d(img_rgb[y1:y2, x1:x2].mean(axis=2), 3)
    ref_g = _box_blur_2d(clean_bg[y1:y2, x1:x2].mean(axis=2), 3)
    r_std = float(np.std(res_g))
    b_std = float(np.std(ref_g))
    if b_std < 0.8:
        # Uniform white paper: penalize large mean brightness drift instead
        drift = abs(float(res_g.mean()) - float(ref_g.mean())) / 255.0
        return round(max(0.0, 1.0 - drift * 4.0), 4)
    if r_std < 1e-5:
        return 0.0
    corr = float(np.corrcoef(res_g.ravel(), ref_g.ravel())[0, 1])
    if math.isnan(corr):
        return 0.0
    return round(max(-1.0, min(1.0, corr)), 4)


def _validate_raw_local_params(raw_params: dict[str, Any]) -> list[str]:
    """Check strict structural validity before clamping so malformed proposals are caught."""
    errors: list[str] = []
    if not isinstance(raw_params, dict):
        return ["local_params_not_dict"]
    for key, val in raw_params.items():
        if key not in LOCAL_PARAMS_BOUNDS:
            errors.append(f"unexpected_key:{key}")
            continue
        typ, lo, hi = LOCAL_PARAMS_BOUNDS[key]
        if isinstance(val, bool):
            errors.append(f"invalid_bool:{key}")
            continue
        try:
            fval = float(val)
        except (TypeError, ValueError):
            errors.append(f"non_numeric:{key}")
            continue
        if math.isnan(fval) or math.isinf(fval):
            errors.append(f"non_finite:{key}")
        elif fval < lo or fval > hi:
            errors.append(f"out_of_bounds:{key}={val}")
        elif key == "patch_size_px" and int(round(fval)) % 2 == 0:
            errors.append(f"even_patch_size:{val}")
    return errors


def evaluate_local_params_gate(
    scene_tag: str,
    baseline_local: dict[str, Any] | None,
    candidate_local: dict[str, Any] | None,
) -> dict[str, Any]:
    """Compare baseline vs. candidate local_params on 4 deterministic synthetic benchmarks."""
    base = sanitize_local_params(baseline_local, None, scene_tag=scene_tag)
    raw_errors = _validate_raw_local_params(candidate_local or {})
    cand = sanitize_local_params(candidate_local, base, scene_tag=scene_tag)

    fixtures = _make_fixtures()
    reasons: list[str] = list(raw_errors)
    case_reports: list[dict[str, Any]] = []

    for fx in fixtures:
        base_img = _simulate_local_render(fx, base)
        cand_img = _simulate_local_render(fx, cand)

        cand_fid = evaluate_non_target_fidelity(fx["source"], cand_img, fx["box"], feather_margin_px=0)
        base_seam = _measure_seam_gradient(base_img, fx["box"])
        cand_seam = _measure_seam_gradient(cand_img, fx["box"])
        base_streak = _measure_streaking_ratio(base_img, fx["clean_bg"], fx["box"])
        cand_streak = _measure_streaking_ratio(cand_img, fx["clean_bg"], fx["box"])
        base_light = _measure_lighting_correlation(base_img, fx["clean_bg"], fx["box"])
        cand_light = _measure_lighting_correlation(cand_img, fx["clean_bg"], fx["box"])

        case_issues: list[str] = []
        if cand_fid.ssim < 0.999:
            case_issues.append(f"non_target_ssim<{0.999} ({cand_fid.ssim})")
        if cand_seam > base_seam * 1.05 + 0.5:
            case_issues.append(f"seam_gradient_regressed ({base_seam}->{cand_seam})")
        if cand_streak > base_streak * 1.05 + 0.02:
            case_issues.append(f"streaking_regressed ({base_streak}->{cand_streak})")
        if fx["kind"] == "text" and cand_light < base_light - 0.03:
            case_issues.append(f"lighting_corr_regressed ({base_light}->{cand_light})")

        for issue in case_issues:
            reasons.append(f"{fx['id']}:{issue}")

        case_reports.append({
            "fixture": fx["id"],
            "kind": fx["kind"],
            "non_target_ssim": cand_fid.ssim,
            "seam_gradient": {"baseline": base_seam, "candidate": cand_seam},
            "streaking_ratio": {"baseline": base_streak, "candidate": cand_streak},
            "lighting_correlation": {"baseline": base_light, "candidate": cand_light},
            "passed": len(case_issues) == 0,
            "issues": case_issues,
        })

    # Additional domain-specific sanity checks on extreme parameter degradations
    if cand["feather_ratio"] < 0.02 and base["feather_ratio"] >= 0.05:
        reasons.append("feather_ratio_collapsed_hard_edge")
    if cand["patch_search_radius_px"] < 24 and base["patch_search_radius_px"] >= 32:
        reasons.append("patch_search_radius_regressed")
    if cand["patch_iterations"] == 1 and base["patch_iterations"] >= 2:
        reasons.append("patch_iterations_regressed_to_1")
    if scene_tag in ("curved_pack", "embossed") and cand["lighting_blend_strength"] < base["lighting_blend_strength"] - 0.25:
        reasons.append("lighting_blend_strength_dropped_sharply")

    return {
        "scene": scene_tag,
        "engine": "opencv" if cv2 is not None else "numpy_fallback",
        "gate_passed": len(reasons) == 0,
        "reasons": reasons,
        "cases": case_reports,
        "baseline_local_params": base,
        "candidate_local_params": cand,
    }


def evaluate_ocr_params_gate(
    baseline_ocr: dict[str, Any] | None,
    candidate_ocr: dict[str, Any] | None,
) -> dict[str, Any]:
    """V0.8.3: Zero-cost offline OCR regression gate ensuring normal-char false-deletion does not rise."""
    from auto_tune import sanitize_ocr_params

    base = sanitize_ocr_params(baseline_ocr)
    cand = sanitize_ocr_params(candidate_ocr, base)

    # Fixed synthetic OCR benchmark cases: normal lines that MUST NOT have last char trimmed,
    # plus genuine crease/artifact cases that SHOULD be trimmed.
    normal_lines = [
        {"id": "doc_normal_1", "gap_ratio": 0.92, "aspect": 2.1, "narrow_ratio": 0.42, "conf": 0.68},
        {"id": "pack_normal_2", "gap_ratio": 1.02, "aspect": 2.4, "narrow_ratio": 0.36, "conf": 0.65},
        {"id": "receipt_normal_3", "gap_ratio": 0.98, "aspect": 2.6, "narrow_ratio": 0.32, "conf": 0.62},
        {"id": "signage_normal_4", "gap_ratio": 1.05, "aspect": 2.5, "narrow_ratio": 0.35, "conf": 0.70},
    ]
    artifact_lines = [
        {"id": "pack_crease_1", "gap_ratio": 1.55, "aspect": 4.2, "narrow_ratio": 0.18, "conf": 0.52},
        {"id": "doc_shadow_2", "gap_ratio": 1.40, "aspect": 3.8, "narrow_ratio": 0.21, "conf": 0.58},
    ]

    def trimmed(case: dict[str, float], p: dict[str, Any]) -> bool:
        weird_gap = case["gap_ratio"] > float(p["trailing_gap_ratio"])
        weird_shape = (
            case["aspect"] > float(p["trailing_aspect_ratio"])
            or case["narrow_ratio"] < float(p["trailing_narrow_ratio"])
        )
        return (weird_gap or weird_shape) and case["conf"] < float(p["trailing_max_confidence"])

    base_false_del = sum(1 for c in normal_lines if trimmed(c, base))
    cand_false_del = sum(1 for c in normal_lines if trimmed(c, cand))
    base_recall = sum(1 for c in artifact_lines if trimmed(c, base))
    cand_recall = sum(1 for c in artifact_lines if trimmed(c, cand))

    reasons: list[str] = []
    if cand_false_del > base_false_del:
        reasons.append(f"normal_char_false_deletion_increased ({base_false_del}->{cand_false_del})")
    if cand_recall < base_recall:
        reasons.append(f"artifact_trim_recall_dropped ({base_recall}->{cand_recall})")

    return {
        "scene": "ocr_post",
        "gate_passed": len(reasons) == 0,
        "reasons": reasons,
        "normal_false_deletions": {"baseline": base_false_del, "candidate": cand_false_del},
        "artifact_recalls": {"baseline": base_recall, "candidate": cand_recall},
        "baseline_ocr_params": base,
        "candidate_ocr_params": cand,
    }


def self_check() -> dict[str, Any]:
    """Verify baseline scoring stability: valid candidate passes, regressed candidate is blocked."""
    base = default_local_params("curved_pack")
    good_cand = dict(base)
    good_cand["patch_search_radius_px"] = min(96, base["patch_search_radius_px"] + 8)
    good_cand["feather_ratio"] = min(0.35, round(base["feather_ratio"] + 0.02, 3))
    good_cand["lighting_blend_strength"] = min(1.0, round(base["lighting_blend_strength"] + 0.05, 3))

    bad_cand = dict(base)
    bad_cand["feather_ratio"] = 0.0
    bad_cand["patch_search_radius_px"] = 16
    bad_cand["patch_iterations"] = 1
    bad_cand["lighting_blend_strength"] = 0.0

    good_res = evaluate_local_params_gate("curved_pack", base, good_cand)
    bad_res = evaluate_local_params_gate("curved_pack", base, bad_cand)

    from auto_tune import default_ocr_params
    ocr_base = default_ocr_params()
    ocr_bad = dict(ocr_base)
    ocr_bad["trailing_gap_ratio"] = 0.85
    ocr_bad["trailing_max_confidence"] = 0.85
    ocr_bad_res = evaluate_ocr_params_gate(ocr_base, ocr_bad)
    ocr_good_res = evaluate_ocr_params_gate(ocr_base, ocr_base)

    ok = (
        bool(good_res["gate_passed"])
        and (not bool(bad_res["gate_passed"]))
        and bool(ocr_good_res["gate_passed"])
        and (not bool(ocr_bad_res["gate_passed"]))
    )
    return {
        "ok": ok,
        "engine": good_res["engine"],
        "good_passed": good_res["gate_passed"],
        "bad_blocked": not bad_res["gate_passed"],
        "bad_reasons": bad_res["reasons"],
        "ocr_good_passed": ocr_good_res["gate_passed"],
        "ocr_bad_blocked": not ocr_bad_res["gate_passed"],
        "ocr_bad_reasons": ocr_bad_res["reasons"],
    }


def main() -> None:
    parser = argparse.ArgumentParser(description="Zero-cost offline anti-regression gate for local_params")
    parser.add_argument("--self-check", action="store_true", help="Run deterministic baseline regression self-check")
    args = parser.parse_args()

    if args.self_check:
        res = self_check()
        print(json.dumps(res, ensure_ascii=False, indent=2))
        if not res["ok"]:
            sys.exit(1)
        return

    parser.print_help()


if __name__ == "__main__":
    main()
