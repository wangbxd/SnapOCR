"""Generate two paid image edits per approved, fixed input. No paid request is retried."""
from __future__ import annotations

import argparse
import base64
import hashlib
from http.client import HTTPException
import io
import json
import math
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time
from collections import Counter
from urllib.error import HTTPError
from uuid import uuid4
from urllib.parse import urlsplit
from urllib.request import build_opener, HTTPRedirectHandler, Request

import numpy as np
from PIL import Image, ImageDraw, ImageOps

from auto_tune import PHOTO_PROMPTS
from metrics import evaluate_non_target_fidelity, evaluate_style_consistency, evaluate_text_accuracy

TEXT = {
    "document": ("只编辑目标位置，逐字模仿相邻原字的字形、字重、斜切、描边、阴影、材质、曲面和反光。严格保持画布尺寸比例、原始构图、位置和周边背景，不移动目标行之外的文字。", .40, .10),
    "embossed": ("只编辑目标位置，精准还原塑料或金属表面的凹凸立体浮雕、高光边缘与投影方向，保持原材质反光不变。", .48, .14),
    "curved_pack": ("只编辑目标位置，使替换文字顺应瓶身或包装曲面透视弯曲，匹配包装印刷油墨、光泽与环境光影。", .50, .14),
    "receipt": ("只编辑目标位置，模仿热敏小票点阵或针打字体的笔画粗细、微弱褪色与纸张噪点，严格对齐列宽与小数点。", .36, .09),
    "signage": ("只编辑目标位置，逐字模仿招牌艺术字的字体风格、描边、立体阴影、材质肌理与透视角度，周边背景严禁改动。", .52, .14),
}
SCENES = {"text": {*TEXT, "translation"}, "photo": set(PHOTO_PROMPTS)}
MODEL = "wan2.7-image-pro"
DASHSCOPE_HOST = "dashscope.aliyuncs.com"
PRICE_MICROCNY = 500_000  # Beijing standard rate per output image.
SIDE = 1024
MAX_RESPONSE = 24 * 1024 * 1024
RESAMPLE = Image.Resampling.LANCZOS
UNASSIGNED_MANIFEST = "0" * 64


def png(image):
    stream = io.BytesIO()
    image.save(stream, format="PNG")
    return stream.getvalue()


def preview(image):
    copy = image.copy()
    copy.thumbnail((768, 768), RESAMPLE)
    stream = io.BytesIO()
    for quality in (83, 68, 52):
        stream.seek(0)
        stream.truncate()
        copy.save(stream, format="JPEG", quality=quality)
        if stream.tell() <= 300_000:
            return stream.getvalue()
    raise ValueError("Preview exceeds storage limit")


def decode_image(content):
    with Image.open(io.BytesIO(content)) as raw:
        if raw.width * raw.height > 2048**2 or min(raw.size) < 32:
            raise ValueError("Invalid image dimensions")
        return ImageOps.exif_transpose(raw).convert("RGB")


def box(value, size):
    if len(value) != 4 or any(type(part) is not int for part in value):
        raise ValueError("Expected a pixel box")
    x0, y0, x1, y1 = value
    if not (0 <= x0 < x1 <= size[0] and 0 <= y0 < y1 <= size[1]):
        raise ValueError("Box outside source")
    return tuple(value)


def safe_input(directory, name):
    path = (directory / name).resolve()
    if not path.is_relative_to(directory) or not path.is_file() or path.stat().st_size > 12 * 1024**2:
        raise ValueError("Invalid fixture input")
    return path.read_bytes()


def load_pack(path, agent, digest):
    raw = path.read_bytes()
    if hashlib.sha256(raw).hexdigest() != digest:
        raise ValueError("Manifest hash mismatch")
    content = json.loads(raw)
    if content["agent"] != agent or not re.fullmatch(r"[A-Za-z0-9_-]{1,60}", content["version"]):
        raise ValueError("Invalid manifest identity")
    samples = content["cases"]
    counts = Counter(sample["scene"] for sample in samples)
    if set(counts) != SCENES[agent] or min(counts.values()) < 3 or len(samples) > 30:
        raise ValueError("Incomplete scene coverage")
    ids, hashes = set(), set()
    for sample in samples:
        key = sample["id"]
        if key in ids or not re.fullmatch(r"[A-Za-z0-9_-]{1,48}", key):
            raise ValueError("Invalid or duplicate case ID")
        ids.add(key)
        content_bytes = safe_input(path.resolve().parent, sample["image"])
        image_hash = hashlib.sha256(content_bytes).hexdigest()
        if image_hash != sample["sha256"] or image_hash in hashes:
            raise ValueError("Input hash mismatch or repeated fixture")
        hashes.add(image_hash)
        source = decode_image(content_bytes)
        pixels_sha = hashlib.sha256(str(source.size).encode() + source.tobytes()).hexdigest()
        if pixels_sha in hashes:
            raise ValueError("Duplicate decoded fixture")
        hashes.add(pixels_sha)
        sample["source"] = source
        if not isinstance(sample["instruction"], str) or not 1 <= len(sample["instruction"].strip()) <= 500:
            raise ValueError("Invalid instruction")
        sample["selection"] = box(sample["selection"], source.size) if sample.get("selection") else None
        sample["protected"] = [box(value, source.size) for value in sample.get("protected", [])]
        if sample["scene"] != "photo_global" and not sample["protected"]:
            raise ValueError("Missing protected regions")
        for rect in sample["protected"]:
            if min(rect[2] - rect[0], rect[3] - rect[1]) < 8:
                raise ValueError("Protected region too small")
        if sample["scene"] not in {"photo_global", "photo_background"} and not sample["selection"]:
            raise ValueError("Missing selection")
        if agent == "text":
            if not re.fullmatch(r"[a-z_+]{3,30}", sample["ocr_lang"]):
                raise ValueError("Invalid OCR language")
            if any(not isinstance(sample.get(key), str) or not 1 <= len(sample[key].strip()) <= 160
                   for key in ("before", "target")):
                raise ValueError("Missing expected text")
        if sample["selection"]:
            x0, y0, x1, y1 = sample["selection"]
            if any(rx0 < x1 and rx1 > x0 and ry0 < y1 and ry1 > y0
                   for rx0, ry0, rx1, ry1 in sample["protected"]):
                raise ValueError("Selection overlaps protected region")
    return content["version"], samples


def expanded(rect, dx, dy, size):
    x0, y0, x1, y1 = rect
    return (max(0, math.floor(x0 - dx)), max(0, math.floor(y0 - dy)),
            min(size[0], math.ceil(x1 + dx)), min(size[1], math.ceil(y1 + dy)))


def prepare(case, policy):
    source, selection, scene = (case[key] for key in ("source", "selection", "scene"))
    full = (0, 0, *source.size)
    crop, edit, feather = full, selection, None
    template = policy.get("scenes", {}).get(scene, {})
    instruction = case["instruction"]
    if scene in TEXT:
        prompt, default_margin, default_feather = TEXT[scene]
        margin = min(.80, max(.15, float(template.get("crop_margin_ratio", default_margin))))
        feather_ratio = min(.25, max(.05, float(template.get("feather_ratio", default_feather))))
        width, height = selection[2] - selection[0], selection[3] - selection[1]
        crop = expanded(selection, max(width * margin, height), max(height * (margin + .2), 8), source.size)
        edit = expanded(selection, max(1, height * .11), max(1, height * .11), source.size)
        feather = max(1, height * feather_ratio)
        instruction = f"把原文「{case['before']}」改为「{case['target']}」。{instruction}"
        if len(case["before"]) != len(case["target"]):
            instruction += "重新排布整行，保留起点、字号和正常字距，清除行尾残留。"
    elif scene == "translation":
        prompt = "将图中文字无痕翻译并替换为目标语言，自动适配原有排版区域、字体风格、配色与背景纹理，严禁改变画面主体。"
        instruction += f"只把「{case['before']}」替换为「{case['target']}」，保持排版和其他文字。"
    else:
        prompt = PHOTO_PROMPTS[scene]
        instruction += "。保留非目标区域的文字、字形和标识。"
    template_prompt = template.get("prompt_template", prompt)
    lower_prompt = template_prompt.lower()
    if not template_prompt.strip() or len(template_prompt) > 400 or any(token in lower_prompt for token in
            ("http://", "https://", "sk-")):
        raise ValueError("Invalid strategy prompt")

    original = source.crop(crop)
    resized = ImageOps.contain(original, (SIDE, SIDE), RESAMPLE)
    left, top = (SIDE - resized.width) // 2, (SIDE - resized.height) // 2
    viewport = (left, top, left + resized.width, top + resized.height)
    canvas = Image.new("RGB", (SIDE, SIDE))
    canvas.paste(resized, (left, top))

    mask = None
    if edit or case["protected"]:
        alpha = Image.new("L", original.size, 255 if edit else 0)
        draw = ImageDraw.Draw(alpha)
        def rect(value):
            return (value[0] - crop[0], value[1] - crop[1],
                    value[2] - crop[0] - 1, value[3] - crop[1] - 1)
        if edit:
            draw.rectangle(rect(edit), fill=0)
        for region in case["protected"]:
            draw.rectangle(rect(region), fill=255)
        if not alpha.histogram()[0]:
            raise ValueError("No editable pixels")
        alpha_canvas = Image.new("L", canvas.size, 255)
        alpha_canvas.paste(alpha.resize(resized.size, Image.Resampling.NEAREST), (left, top))
        mask = Image.new("RGBA", canvas.size, "white")
        mask.putalpha(alpha_canvas)
        if selection:
            x = left + int(((selection[0] + selection[2]) / 2 - crop[0]) * resized.width / original.width)
            y = top + int(((selection[1] + selection[3]) / 2 - crop[1]) * resized.height / original.height)
            instruction += f"选区中心 ({x},{y})，左上为原点。"
    return canvas, mask, f"{template_prompt}\n{instruction}", crop, viewport, edit, feather


def restore(case, prepared, generated):
    _, _, _, crop, viewport, edit, feather = prepared
    if abs(generated.width - SIDE) > 8 or abs(generated.height - SIDE) > 8:
        raise ValueError("Provider output size mismatch")
    if generated.size != (SIDE, SIDE):
        generated = generated.resize((SIDE, SIDE), RESAMPLE)
    source = case["source"]
    new_crop = generated.crop(viewport).resize((crop[2] - crop[0], crop[3] - crop[1]), RESAMPLE)
    if case["scene"] in TEXT:
        x0, y0, x1, y1 = edit
        y, x = np.ogrid[crop[1]:crop[3], crop[0]:crop[2]]
        dx = np.minimum(x + .5 - x0, x1 - x - .5)
        dy = np.minimum(y + .5 - y0, y1 - y - .5)
        ratio = (np.minimum(dx, dy) / feather).clip(0, 1)
        weights = Image.fromarray((255 * ratio**2 * (3 - 2 * ratio)).astype(np.uint8))
        output = source.copy()
        output.paste(new_crop, crop[:2], weights)
        return output
    return new_crop


def tesseract(image, lang):
    result = subprocess.run(["tesseract", "stdin", "stdout", "-l", lang, "--psm", "7"],
                            input=png(image), capture_output=True, check=True, timeout=20)
    return result.stdout.decode("utf-8")


def score(case, output, recognize):
    source = case["source"]
    metrics = {"ssim": None, "mae": None, "ocr": None, "style": None}
    pairs = [evaluate_non_target_fidelity(np.asarray(source.crop(rect)), np.asarray(output.crop(rect)),
                                           (0, 0, 0, 0), feather_margin_px=0)
             for rect in case["protected"]]
    if case["selection"] and case["scene"] not in {"photo_background", "photo_global"}:
        rect = case["selection"]
        margin = math.ceil((rect[3] - rect[1]) * .11) + 4
        pairs.append(evaluate_non_target_fidelity(np.asarray(source), np.asarray(output), rect, margin))
    if pairs:
        metrics.update(ssim=min(pair.ssim for pair in pairs), mae=max(pair.pixel_mae for pair in pairs))
    if case["scene"] in SCENES["text"]:
        rect = case["selection"]
        patch = output.crop(rect)
        scale = max(1, min(4, 72 / patch.height))
        patch = patch.resize((round(patch.width * scale), round(patch.height * scale)), RESAMPLE)
        accuracy = evaluate_text_accuracy(recognize(patch, case["ocr_lang"]), case["target"])
        style = evaluate_style_consistency(np.asarray(source), np.asarray(output), rect)
        metrics.update(ocr=accuracy.char_accuracy, style=style.verdict)
    return metrics


def regressed(old, new):
    return ((new["ssim"] is not None and
             (new["ssim"] < .95 or old["ssim"] - new["ssim"] > .015 or new["mae"] > old["mae"] + 2))
            or (new["ocr"] is not None and (new["ocr"] < .85 or old["ocr"] - new["ocr"] > .02))
            or (old["style"] == "match" and new["style"] != "match"))


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def read_response(opener, request, deadline, limit):
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        raise TimeoutError("DashScope deadline exceeded")
    with opener.open(request, timeout=remaining) as response:
        chunks, length = [], 0
        while chunk := response.read1(65536):
            length += len(chunk)
            if length > limit or time.monotonic() >= deadline:
                raise TimeoutError("DashScope response exceeded request limits")
            chunks.append(chunk)
        return b"".join(chunks)


def read_dashscope_get(opener, request, deadline, limit):
    # Only retry read-only operations. The preceding POST can be billed and is never repeated.
    for attempt in range(3):
        try:
            return read_response(opener, request, min(deadline, time.monotonic() + 20), limit)
        except HTTPError as error:
            if error.code not in (429, 500, 502, 503, 504) or attempt == 2:
                raise
        except (OSError, HTTPException):
            if attempt == 2:
                raise
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise TimeoutError("DashScope GET deadline exceeded")
        time.sleep(min(2 ** attempt, remaining))


def read_oss_image(opener, url, deadline):
    # OSS can finish generation even when a large signed download stalls. Range reads
    # bound each transfer and keep bytes already recovered without submitting again.
    chunks, offset, total, etag = [], 0, None, None
    step = 256 * 1024
    while total is None or offset < total:
        size = step
        for attempt in range(3):
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError("DashScope image download deadline exceeded")
            end = offset + size - 1
            request = Request(url, headers={"Range": f"bytes={offset}-{end}", "Cache-Control": "no-cache"})
            try:
                with opener.open(request, timeout=min(45, remaining)) as response:
                    if response.status == 200 and offset == 0:
                        content = response.read(MAX_RESPONSE + 1)
                        if not content or len(content) > MAX_RESPONSE:
                            raise ValueError("Invalid DashScope image size")
                        return content
                    match = re.fullmatch(r"bytes (\d+)-(\d+)/(\d+)", response.headers.get("Content-Range", ""))
                    if response.status != 206 or match is None:
                        raise ValueError("Invalid DashScope image range")
                    first, last, full_length = (int(value) for value in match.groups())
                    current_etag = response.headers.get("ETag")
                    if (first != offset or not first <= last <= end or not last < full_length <= MAX_RESPONSE
                            or (total is not None and full_length != total)
                            or (etag is not None and current_etag != etag)):
                        raise ValueError("Inconsistent DashScope image range")
                    length = last - first + 1
                    chunk = response.read(length + 1)
                    if len(chunk) != length:
                        raise HTTPException("Incomplete DashScope image range")
                chunks.append(chunk)
                offset, total, etag = last + 1, full_length, current_etag
                step = size
                break
            except HTTPError as error:
                if error.code not in (429, 500, 502, 503, 504) or attempt == 2:
                    raise
            except (OSError, HTTPException):
                if attempt == 2:
                    raise
            size = max(128 * 1024, size // 2)
    return b"".join(chunks)


def dashscope_edit(api_key, host, timeout, prepared, sample, accepted):
    deadline = time.monotonic() + timeout
    task = dashscope_submit(api_key, host, prepared, sample, accepted, deadline)
    return dashscope_task(api_key, host, task, deadline) if task else (None, None)


def dashscope_submit(api_key, host, prepared, sample, accepted, deadline):
    if host != DASHSCOPE_HOST and not re.fullmatch(r"[a-z0-9-]+\.cn-beijing\.maas\.aliyuncs\.com", host):
        raise ValueError("Invalid DashScope Beijing host")
    canvas, mask, prompt, *_ = prepared
    seed = int.from_bytes(hashlib.sha256(sample.encode()).digest()[:4], "big") & 0x7fffffff
    parameters = {"size": f"{SIDE}*{SIDE}", "n": 1, "watermark": False,
                  "enable_sequential": False, "seed": seed}
    if mask:
        selection = ImageOps.invert(mask.getchannel("A")).getbbox()
        if selection and selection != (0, 0, SIDE, SIDE):
            parameters["bbox_list"] = [[selection]]
    image_url = "data:image/png;base64," + base64.b64encode(png(canvas)).decode("ascii")
    payload = {"model": MODEL, "input": {"messages": [{"role": "user",
               "content": [{"image": image_url}, {"text": prompt}]}]}, "parameters": parameters}
    headers = {"Authorization": f"Bearer {api_key}", "Content-Type": "application/json"}
    base = f"https://{host}/api/v1"
    request = Request(base + "/services/aigc/image-generation/generation",
                      data=json.dumps(payload).encode("utf-8"), headers={**headers, "X-DashScope-Async": "enable"})
    opener = build_opener(NoRedirect())
    try:
        data = json.loads(read_response(opener, request, deadline, 2_000_000))
    except HTTPError as error:
        if error.code in (400, 401, 403, 404, 413, 415, 422, 429):
            accepted(error.headers.get("x-request-id"), None)
            return None
        raise

    output = data.get("output") or {}
    task = output.get("task_id")
    accepted(data.get("request_id"), task if isinstance(task, str) else None)
    if not isinstance(task, str) or not re.fullmatch(r"[a-fA-F0-9-]{36}", task):
        if data.get("code") and not task:
            return None
        raise ValueError("Expected DashScope task ID")
    return task


def dashscope_task(api_key, host, task, deadline):
    if host != DASHSCOPE_HOST and not re.fullmatch(r"[a-z0-9-]+\.cn-beijing\.maas\.aliyuncs\.com", host):
        raise ValueError("Invalid DashScope Beijing host")
    if not re.fullmatch(r"[a-fA-F0-9-]{36}", task):
        raise ValueError("Invalid DashScope task ID")
    opener = build_opener(NoRedirect())
    poll = Request(f"https://{host}/api/v1/tasks/{task}", headers={"Authorization": f"Bearer {api_key}"})
    while True:
        data = json.loads(read_dashscope_get(opener, poll, deadline, 2_000_000))
        output = data.get("output") or {}
        if output.get("task_status") not in ("PENDING", "RUNNING"):
            break
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise TimeoutError("DashScope task pending")
        time.sleep(min(3, remaining))

    status = output.get("task_status")
    if status in ("FAILED", "CANCELED"):
        return None, {"image_count": 0}
    if status != "SUCCEEDED":
        raise ValueError("DashScope task outcome unknown")

    usage = data.get("usage")
    image_count = usage.get("image_count") if isinstance(usage, dict) else None
    usage = {"image_count": image_count} if type(image_count) is int and image_count >= 0 else None
    urls = [item["image"] for choice in output.get("choices", [])
            for item in choice.get("message", {}).get("content", [])
            if isinstance(item.get("image"), str)]
    if len(urls) != 1 or image_count not in (None, 1):
        return None, usage
    url = urlsplit(urls[0])
    if (url.scheme != "https" or url.username or url.password or url.port not in (None, 443)
            or not re.fullmatch(r"dashscope[-a-z0-9]*\.oss-[a-z0-9-]+\.aliyuncs\.com", url.hostname or "")):
        return None, usage
    # The signed OSS URL is used in memory and receives no DashScope credentials.
    return read_oss_image(opener, urls[0], deadline), usage


def open_db(url):
    import psycopg
    from psycopg.rows import dict_row
    return psycopg.connect(url, autocommit=True, row_factory=dict_row, connect_timeout=15,
                           sslmode="verify-full", sslrootcert=str(Path(__file__).with_name("supabase-root-2021.crt")))


def has_local_policy_changes(baseline, candidate):
    """A cloud image edit cannot validate on-device parameters."""
    for key in ("ocr_params", "doc_params"):
        if baseline.get(key) != candidate.get(key):
            return True
    old_scenes = baseline.get("scenes", {})
    new_scenes = candidate.get("scenes", {})
    return any(
        old_scenes.get(scene, {}).get("local_params") != new_scenes.get(scene, {}).get("local_params")
        for scene in old_scenes.keys() | new_scenes.keys()
    )


def prepare_comparison_pack(folder, cfg):
    if not cfg.get("automatic_fixture"):
        if folder is None:
            raise ValueError("Private fixture directory is not configured")
        digest = cfg["manifest_sha"]
        name, cases = load_pack(folder / (digest + ".json"), cfg["agent"], digest)
        return digest, name, cases

    # This built-in set is independent of contributed training material.
    from make_comparison_fixtures import create

    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory)
        digest = create(path, agents=(cfg["agent"],))[cfg["agent"]]
        if cfg["manifest_sha"] not in (UNASSIGNED_MANIFEST, digest):
            raise ValueError("Generated fixture differs from the pinned benchmark")
        name, cases = load_pack(path / (digest + ".json"), cfg["agent"], digest)
        return digest, name, cases


def claim(db, cfg, set_name, cases, digest=None):
    with db.transaction():
        # Match the admission trigger's lock order.
        head = db.execute("""
            select * from public.snapocr_agent_heads where agent=%s and draft is not null and trial is null
            for update
        """, (cfg["agent"],)).fetchone()
        if not head:
            return None
        current = db.execute("select * from public.snapocr_comparison_config where agent=%s for update",
                             (cfg["agent"],)).fetchone()
        if current != cfg:
            return None
        rows = db.execute("select version,policy_json from public.snapocr_agent_policies where version in (%s,%s)",
                          (head["live"], head["draft"])).fetchall()
        policies = {row["version"]: row["policy_json"] for row in rows}
        if len(policies) != 2 or has_local_policy_changes(policies[head["live"]], policies[head["draft"]]):
            print(f"{cfg['agent']}: draft needs an on-device comparison", flush=True)
            return None
        if cfg.get("automatic_fixture") and cfg["manifest_sha"] == UNASSIGNED_MANIFEST:
            if not digest or digest == UNASSIGNED_MANIFEST:
                raise ValueError("Verified automatic fixture is required")
            db.execute("""update public.snapocr_comparison_config set manifest_sha=%s
                          where agent=%s""", (digest, cfg["agent"]))
            cfg["manifest_sha"] = digest
        spent = db.execute("""select coalesce(sum(reserved_microcny),0) amount
             from public.snapocr_comparisons where agent=%s and approval_ref=%s""",
                           (cfg["agent"], cfg["approval_ref"])).fetchone()["amount"]
        required = len(cases) * 2 * cfg["call_microcny"]
        over_budget = required > min(cfg["ceiling_microcny"], cfg["total_microcny"] - spent)
        job = db.execute("""
            insert into public.snapocr_comparisons
              (agent,baseline,candidate,manifest_sha,approval_ref,set_name,model,expires_at,expected,ceiling_microcny,status,finished_at)
            select %s,%s,%s,%s,%s,%s,%s,%s,%s,%s,
              case when %s then 'budget' else 'running' end,case when %s then now() end
            where not exists(select 1 from public.snapocr_comparisons where agent=%s and status='running')
             and %s > clock_timestamp()
            on conflict(agent,baseline,candidate,manifest_sha) do nothing returning *
        """, (cfg["agent"], head["live"], head["draft"], cfg["manifest_sha"], cfg["approval_ref"], set_name, MODEL,
              cfg["expires_at"], len(cases), cfg["ceiling_microcny"],
              over_budget, over_budget, cfg["agent"], cfg["expires_at"])).fetchone()
        if not job:
            return None
        with db.cursor() as cursor:
            cursor.executemany("insert into public.snapocr_comparison_cases(batch,sample,scene) values(%s,%s,%s)",
                               [(job["id"], case["id"], case["scene"]) for case in cases])
        return job, policies


def reserve(db, cfg, job, sample, side, request_id):
    with db.transaction():
        head = db.execute("select live,draft,trial from public.snapocr_agent_heads where agent=%s for share",
                          (job["agent"],)).fetchone()
        if head != {"live": job["baseline"], "draft": job["candidate"], "trial": None}:
            return "stopped"
        current = db.execute("""select *, expires_at > clock_timestamp() + timeout_seconds * interval '1 second'
                               as in_time from public.snapocr_comparison_config where agent=%s for share""",
                             (job["agent"],)).fetchone()
        if current is None or not current.pop("in_time") or current != cfg:
            return "stopped"
        touched = db.execute("""update public.snapocr_comparisons
            set reserved_microcny=reserved_microcny+%s
            where id=%s and status='running' and reserved_microcny+%s<=ceiling_microcny
            returning id""", (cfg["call_microcny"], job["id"], cfg["call_microcny"])).fetchone()
        if not touched:
            return "budget"
        db.execute("""insert into public.snapocr_comparison_calls
                   (batch,sample,side,reserved_microcny,client_request_id) values(%s,%s,%s,%s,%s)""",
                   (job["id"], sample, side, cfg["call_microcny"], request_id))
        return None


def process(db, cfg, job, policies, cases, generate, recognize, *, recover=None, finish=True):
    from psycopg.types.json import Jsonb

    if job["status"] != "running":
        return job["status"]
    batch, missing, regression, stop = job["id"], False, False, None
    for case in cases:
        sample, started = case["id"], time.monotonic()
        results = {}
        for side, version in (("old", job["baseline"]), ("new", job["candidate"])):
            try:
                prepared = prepare(case, policies[version])
            except (KeyError, TypeError, ValueError, OverflowError):
                missing = True
                break
            debit = None
            if recover:
                debit = db.execute("""select client_request_id,provider_task_id from public.snapocr_comparison_calls
                                       where batch=%s and sample=%s and side=%s""", (batch, sample, side)).fetchone()
            client_request_id = debit["client_request_id"] if debit else uuid4()
            if debit and not debit["provider_task_id"]:
                stop = "uncertain"
                break
            if not debit:
                stop = reserve(db, cfg, job, sample, side, client_request_id)
                if stop:
                    break

            def accepted(request_id, task_id):
                db.execute("""
                    update public.snapocr_comparison_calls set request_id=%s,provider_task_id=%s
                    where client_request_id=%s
                """, (str(request_id)[:128] if request_id else None,
                      str(task_id)[:128] if task_id else None, client_request_id))

            try:
                if debit:
                    content, usage = recover(cfg["timeout_seconds"], debit["provider_task_id"])
                else:
                    content, usage = generate(cfg["timeout_seconds"], prepared, sample, accepted)
            except (OSError, ValueError, HTTPException):
                # The request may have been billed. Reconcile the recorded task before taking action.
                stop = "uncertain"
                break
            count = usage.get("image_count") if isinstance(usage, dict) else None
            estimate = count * PRICE_MICROCNY if type(count) is int and count >= 0 else None
            db.execute("""
                update public.snapocr_comparison_calls set acknowledged_at=clock_timestamp(),usage=%s,
                    estimated_microcny=%s where client_request_id=%s
            """, (Jsonb(usage), estimate, client_request_id))
            if estimate is not None and estimate > cfg["call_microcny"]:
                stop = "budget"
                break
            if not content:
                missing = True
                if usage is None:
                    stop = "missing"
                break
            try:
                output = restore(case, prepared, decode_image(content))
                results[side] = (preview(output), score(case, output, recognize))
            except (OSError, ValueError, KeyError, IndexError, TypeError, subprocess.SubprocessError):
                missing = True
                break
        elapsed = round((time.monotonic() - started) * 1000)
        if len(results) == 2:
            old_image, old_metrics = results["old"]
            new_image, new_metrics = results["new"]
            failed = regressed(old_metrics, new_metrics)
            regression = regression or failed
            instruction = case["instruction"]
            if case["scene"] in SCENES["text"]:
                instruction += f"\n把「{case['before']}」换为「{case['target']}」。"
            with db.transaction():
                db.execute("""insert into public.snapocr_comparison_images
                    (batch,sample,source,old_image,new_image,instruction) values(%s,%s,%s,%s,%s,%s)""",
                           (batch, sample, preview(case["source"]), old_image, new_image, instruction))
                db.execute("""update public.snapocr_comparison_cases set status='complete',old_metrics=%s,new_metrics=%s,
                    elapsed_ms=%s,regression=%s where batch=%s and sample=%s""",
                           (Jsonb(old_metrics), Jsonb(new_metrics), elapsed, failed, batch, sample))
        else:
            db.execute("""update public.snapocr_comparison_cases set status=%s,elapsed_ms=%s where batch=%s and sample=%s""",
                       ("uncertain" if stop == "uncertain" else "missing", elapsed, batch, sample))
        if stop:
            break
    outcome = stop or ("missing" if missing else "regression" if regression else "review")
    if finish:
        db.execute("""update public.snapocr_comparisons set status=%s,finished_at=clock_timestamp()
                      where id=%s and status='running'""", (outcome, batch))
    return outcome


def poll(db, folder, generate, recognize=tesseract):
    from datetime import datetime, timezone

    db.execute("select public.snapocr_comparison_cleanup()")
    configs = db.execute("""select c.* from public.snapocr_comparison_config c join public.snapocr_agent_heads h using(agent)
         where c.enabled and c.expires_at>clock_timestamp() and h.draft is not null and h.trial is null""").fetchall()
    for cfg in configs:
        if (cfg["model"] != MODEL or cfg["expires_at"] <= datetime.now(timezone.utc)
                or cfg["call_microcny"] < PRICE_MICROCNY):
            continue
        try:
            digest, pack_name, cases = prepare_comparison_pack(folder, cfg)
            if recognize is tesseract and cfg["agent"] == "text":
                installed = subprocess.run(["tesseract", "--list-langs"], capture_output=True,
                                           check=True, timeout=10).stdout.decode().splitlines()
                if any(not set(case["ocr_lang"].split("+")) <= set(installed) for case in cases):
                    raise ValueError("Missing OCR language data")
        except (KeyError, ValueError, OSError, TypeError, subprocess.SubprocessError):
            print(f"{cfg['agent']}: fixed set or OCR preflight failed", flush=True)
            continue
        claimed = claim(db, cfg, pack_name, cases, digest)
        if claimed:
            job, policies = claimed
            try:
                outcome = process(db, cfg, job, policies, cases, generate, recognize)
            except Exception:
                # A committed in-flight debit may already have crossed the network.
                db.execute("""update public.snapocr_comparisons set status='uncertain',finished_at=clock_timestamp()
                              where id=%s and status='running'""", (job["id"],))
                raise
            print(f"{cfg['agent']} {job['id']}: {outcome}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pack-dir", type=Path, help="Directory for previously configured private benchmarks")
    parser.add_argument("--watch", action="store_true")
    args = parser.parse_args()
    if os.getenv("SNAPOCR_ENABLE_PAID_COMPARISON") != "1":
        return
    key = os.environ["DASHSCOPE_API_KEY"]
    host = os.getenv("SNAPOCR_COMPARISON_DASHSCOPE_HOST", DASHSCOPE_HOST)
    if not key.strip():
        raise SystemExit("Missing evaluation project key")
    while True:
        try:
            with open_db(os.environ["SUPABASE_DB_URL"]) as connection:
                poll(connection, args.pack_dir, lambda timeout, prepared, sample, accepted:
                     dashscope_edit(key, host, timeout, prepared, sample, accepted))
        except Exception as error:
            # Request errors and fixture contents may contain sensitive material.
            print(f"Comparison worker: {type(error).__name__}", flush=True)
            if not args.watch:
                raise SystemExit(1) from None
        if not args.watch:
            return
        time.sleep(60)


if __name__ == "__main__":
    main()
