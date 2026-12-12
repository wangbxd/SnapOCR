from __future__ import annotations

import hashlib
from dataclasses import dataclass, field
from pathlib import Path
from typing import Iterable, Sequence


@dataclass
class EvalSample:
    sample_id: str
    scene_tag: str
    source_image_path: str
    result_image_path: str
    original_text: str
    target_text: str
    ocr_text: str
    edit_box: tuple[int, int, int, int]  # (x1, y1, x2, y2) in crop pixel coordinates
    latency_ms: float = 0.0
    timed_out: bool = False
    failed: bool = False
    estimated_cost_cny: float = 0.0
    status: str = "approved"
    source_group_hash: str = ""
    extra: dict = field(default_factory=dict)


def compute_image_hash(path: str | Path) -> str:
    data = Path(path).read_bytes()
    return hashlib.sha256(data).hexdigest()


def split_dataset_by_source_hash(
    samples: Iterable[EvalSample],
    validation_ratio: float = 0.3,
) -> tuple[list[EvalSample], list[EvalSample]]:
    """Deduplicate & deterministically split samples into (tuning, validation).

    Guarantees:
    1. Withdrawn or rejected samples are strictly excluded.
    2. Crops sharing the same original image hash never appear in both sets.
    """
    active = [s for s in samples if s.status not in {"withdrawn", "rejected"}]
    groups: dict[str, list[EvalSample]] = {}
    for sample in active:
        group_key = sample.source_group_hash or compute_image_hash(sample.source_image_path)
        groups.setdefault(group_key, []).append(sample)

    tuning: list[EvalSample] = []
    validation: list[EvalSample] = []
    threshold = int(max(0.0, min(1.0, validation_ratio)) * 1000)

    for group_key in sorted(groups.keys()):
        bucket = int(hashlib.sha256(group_key.encode("utf-8")).hexdigest()[:8], 16) % 1000
        target_list = validation if bucket < threshold else tuning
        target_list.extend(groups[group_key])

    return tuning, validation


def assert_disjoint_splits(tuning: Sequence[EvalSample], validation: Sequence[EvalSample]) -> None:
    tuning_hashes = {s.source_group_hash or compute_image_hash(s.source_image_path) for s in tuning}
    val_hashes = {s.source_group_hash or compute_image_hash(s.source_image_path) for s in validation}
    overlap = tuning_hashes & val_hashes
    if overlap:
        raise AssertionError(f"Dataset leakage detected for source hashes: {sorted(overlap)}")
