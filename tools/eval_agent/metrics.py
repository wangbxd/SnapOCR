from __future__ import annotations

import math
from dataclasses import dataclass
from difflib import SequenceMatcher
from pathlib import Path

import numpy as np
from PIL import Image

try:
    import cv2  # type: ignore
except Exception:  # pragma: no cover
    cv2 = None

try:
    from skimage.metrics import structural_similarity as _skimage_ssim  # type: ignore
except Exception:  # pragma: no cover
    _skimage_ssim = None


@dataclass
class TextAccuracyResult:
    classification: str  # exact_match | readable_diff | unreadable
    char_accuracy: float


@dataclass
class NonTargetFidelityResult:
    ssim: float
    pixel_mae: float


@dataclass
class StyleConsistencyResult:
    verdict: str  # match | mismatch | undetermined
    stroke_ratio_diff: float
    color_delta: float
    angle_diff_deg: float


def load_rgb(path: str | Path) -> np.ndarray:
    img = Image.open(path).convert("RGB")
    return np.asarray(img, dtype=np.uint8)


def evaluate_text_accuracy(ocr_text: str, target_text: str) -> TextAccuracyResult:
    norm_ocr = "".join(ocr_text.split())
    norm_target = "".join(target_text.split())
    if not norm_target:
        return TextAccuracyResult("exact_match" if not norm_ocr else "readable_diff", 1.0 if not norm_ocr else 0.0)
    if not norm_ocr:
        return TextAccuracyResult("unreadable", 0.0)
    if norm_ocr == norm_target:
        return TextAccuracyResult("exact_match", 1.0)
    ratio = SequenceMatcher(None, norm_ocr, norm_target).ratio()
    if ratio < 0.45:
        return TextAccuracyResult("unreadable", round(ratio, 4))
    return TextAccuracyResult("readable_diff", round(ratio, 4))


def _fallback_ssim(a: np.ndarray, b: np.ndarray) -> float:
    a_f = a.astype(np.float64)
    b_f = b.astype(np.float64)
    c1 = (0.01 * 255.0) ** 2
    c2 = (0.03 * 255.0) ** 2
    mu_x = float(a_f.mean())
    mu_y = float(b_f.mean())
    var_x = float(a_f.var())
    var_y = float(b_f.var())
    cov_xy = float(((a_f - mu_x) * (b_f - mu_y)).mean())
    num = (2 * mu_x * mu_y + c1) * (2 * cov_xy + c2)
    den = (mu_x**2 + mu_y**2 + c1) * (var_x + var_y + c2)
    return max(0.0, min(1.0, num / den)) if den > 0 else 1.0


def evaluate_non_target_fidelity(
    source_rgb: np.ndarray,
    result_rgb: np.ndarray,
    edit_box: tuple[int, int, int, int],
    feather_margin_px: int = 4,
) -> NonTargetFidelityResult:
    if source_rgb.shape != result_rgb.shape:
        res_img = Image.fromarray(result_rgb).resize((source_rgb.shape[1], source_rgb.shape[0]))
        result_rgb = np.asarray(res_img, dtype=np.uint8)

    h, w = source_rgb.shape[:2]
    x1, y1, x2, y2 = edit_box
    x1 = max(0, x1 - feather_margin_px)
    y1 = max(0, y1 - feather_margin_px)
    x2 = min(w, x2 + feather_margin_px)
    y2 = min(h, y2 + feather_margin_px)

    mask = np.ones((h, w), dtype=bool)
    mask[y1:y2, x1:x2] = False
    if not mask.any():
        return NonTargetFidelityResult(ssim=1.0, pixel_mae=0.0)

    diff = np.abs(source_rgb[mask].astype(np.float32) - result_rgb[mask].astype(np.float32))
    mae = float(diff.mean())

    src_masked = source_rgb.copy()
    res_masked = result_rgb.copy()
    src_masked[~mask] = 0
    res_masked[~mask] = 0

    src_gray = src_masked.mean(axis=2).astype(np.uint8)
    res_gray = res_masked.mean(axis=2).astype(np.uint8)
    if _skimage_ssim is not None and min(h, w) >= 7:
        ssim_val = float(_skimage_ssim(src_gray, res_gray, data_range=255))
    else:
        ssim_val = _fallback_ssim(src_gray, res_gray)

    return NonTargetFidelityResult(ssim=round(max(0.0, min(1.0, ssim_val)), 4), pixel_mae=round(mae, 4))


def _extract_foreground_stats(patch_rgb: np.ndarray) -> tuple[float, np.ndarray, float] | None:
    if patch_rgb.size == 0 or patch_rgb.shape[0] < 4 or patch_rgb.shape[1] < 4:
        return None
    gray = patch_rgb.mean(axis=2)
    border = np.concatenate([gray[0, :], gray[-1, :], gray[:, 0], gray[:, -1]])
    bg_lum = float(np.median(border))
    dist = np.abs(gray - bg_lum)
    thresh = max(18.0, float(np.percentile(dist, 75)))
    fg = dist >= thresh
    fg_count = int(fg.sum())
    if fg_count < 10 or fg_count > int(fg.size * 0.85):
        return None

    fg_color = patch_rgb[fg].mean(axis=0)
    if cv2 is not None:
        dt = cv2.distanceTransform(fg.astype(np.uint8), cv2.DIST_L2, 3)
        stroke_width = float(np.median(dt[fg]) * 2.0)
    else:
        # Approximate stroke thickness via area / perimeter ratio
        padded = np.pad(fg, 1, mode="constant", constant_values=False)
        edges = fg & (~padded[:-2, 1:-1] | ~padded[2:, 1:-1] | ~padded[1:-1, :-2] | ~padded[1:-1, 2:])
        perimeter = max(1, int(edges.sum()))
        stroke_width = float(2.0 * fg_count / perimeter)

    ys, xs = np.nonzero(fg)
    if len(xs) >= 10:
        cov = np.cov(xs.astype(np.float64), ys.astype(np.float64))
        eigvals, eigvecs = np.linalg.eigh(cov)
        major = eigvecs[:, int(np.argmax(eigvals))]
        angle_deg = math.degrees(math.atan2(major[1], major[0]))
    else:
        angle_deg = 0.0

    return stroke_width, fg_color, angle_deg


def evaluate_style_consistency(
    source_rgb: np.ndarray,
    result_rgb: np.ndarray,
    edit_box: tuple[int, int, int, int],
) -> StyleConsistencyResult:
    h, w = source_rgb.shape[:2]
    x1, y1, x2, y2 = edit_box
    x1, y1 = max(0, x1), max(0, y1)
    x2, y2 = min(w, x2), min(h, y2)

    src_patch = source_rgb[y1:y2, x1:x2]
    res_patch = result_rgb[y1:y2, x1:x2]
    src_stats = _extract_foreground_stats(src_patch)
    res_stats = _extract_foreground_stats(res_patch)
    if src_stats is None or res_stats is None:
        return StyleConsistencyResult("undetermined", 0.0, 0.0, 0.0)

    s_stroke, s_color, s_angle = src_stats
    r_stroke, r_color, r_angle = res_stats

    stroke_ratio_diff = abs(r_stroke - s_stroke) / max(s_stroke, 1.0)
    color_delta = float(np.linalg.norm(r_color - s_color))
    raw_angle = abs(r_angle - s_angle) % 180.0
    angle_diff = min(raw_angle, 180.0 - raw_angle)

    is_match = stroke_ratio_diff <= 0.35 and color_delta <= 45.0 and angle_diff <= 15.0
    return StyleConsistencyResult(
        verdict="match" if is_match else "mismatch",
        stroke_ratio_diff=round(stroke_ratio_diff, 4),
        color_delta=round(color_delta, 2),
        angle_diff_deg=round(angle_diff, 2),
    )
