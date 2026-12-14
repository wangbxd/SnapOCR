"""V0.7.5: Multi-turn error attribution, sanitized case memory extraction,
lexical retrieval with conflict detection, and safe prompt composition.
"""
from __future__ import annotations

from dataclasses import dataclass
from difflib import SequenceMatcher
import re
import time
from typing import Any

from auto_tune import FORBIDDEN_PATTERN, PHOTO_PROMPTS, sanitize_session_history

UNDO_CUES = (
    "撤销", "还原", "恢复原图", "不要刚才", "取消修改", "回退", "撤回上一步", "undo", "revert", "restore original",
)
CORRECTION_CUES = (
    "恢复", "找回", "误删", "误改", "写错", "漏字", "残影", "重影", "穿帮", "别改", "不要改",
    "保留原", "保留标志", "保留logo", "修正", "不对", "偏移", "糊了", "边缘发虚", "颜色不对",
    "还原标志", "改回去", "fix", "restore logo", "keep logo", "wrong text",
)
NEW_REQUEST_CUES = (
    "再调", "再亮", "再暗", "调暖", "调冷", "加一点", "顺便", "另外", "增加", "换个",
    "改成暖色", "提高对比", "加点氛围", "背景虚化", "再加", "also", "warmer", "brighter",
)
VAGUE_CUES = ("再改一下", "再试下", "调整一下", "优化一下", "不太行", "换一个")

SYNONYM_GROUPS: tuple[tuple[str, ...], ...] = (
    ("标志", "logo", "商标", "徽标", "图标"),
    ("残影", "重影", "痕迹", "印子"),
    ("背景", "底色", "底图"),
    ("浮雕", "钢印", "压印", "凹凸"),
    ("字体", "字形", "字重", "笔画"),
    ("边缘", "轮廓", "接缝", "发虚"),
)

EMAIL_PATTERN = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")
PHONE_PATTERN = re.compile(r"(?<!\d)(?:\+?86[- ]?)?1[3-9]\d{9}(?!\d)")
LONG_NUM_PATTERN = re.compile(r"\b\d{6,}\b")
QUOTED_TEXT_PATTERN = re.compile(r"[“\"「][^”\"」]{1,40}[”\"」]")

CONFLICT_PAIRS: tuple[tuple[tuple[str, ...], tuple[str, ...]], ...] = (
    (("换背景", "更换背景", "替换背景", "背景换成"), ("保留原背景", "不改背景", "背景保持不变")),
    (("消除", "去掉", "删除", "移除"), ("保留全部主体", "不要删除任何元素")),
    (("调暖", "暖色调"), ("保持冷色调", "不要调暖")),
    (("调冷", "冷色调"), ("保持暖色调", "不要调冷")),
)

SCENE_DEFAULT_TITLES = {
    "document": "白底文档原位改字经验",
    "embossed": "浮雕材质文字还原经验",
    "curved_pack": "曲面包装印刷改字经验",
    "receipt": "票据点阵字体对齐经验",
    "signage": "招牌艺术字材质融合经验",
    "translation": "全图无痕译图版面保护经验",
    "photo_remove": "图片消除无残影经验",
    "photo_replace": "局部替换光影比例经验",
    "photo_background": "换背景主体与标识保护经验",
    "photo_global": "整图精修保留历史修改经验",
}


@dataclass(frozen=True)
class TurnAttributionResult:
    attribution: str  # correction | retry | undo | new_request | uncertain
    confidence: float
    turn_count: int
    summary: str
    needs_review: bool
    reason: str


def sanitize_memory_text(raw: str, max_len: int = 240) -> str:
    """Strip URLs, API keys, emails, phones, and long numeric IDs."""
    text = str(raw or "").strip()
    text = FORBIDDEN_PATTERN.sub("[redacted]", text)
    text = EMAIL_PATTERN.sub("[email]", text)
    text = PHONE_PATTERN.sub("[phone]", text)
    text = LONG_NUM_PATTERN.sub("[num]", text)
    text = re.sub(r"\s+", " ", text).strip()
    return text[:max_len]


def _has_any(text: str, cues: tuple[str, ...]) -> bool:
    low = text.lower()
    return any(cue in low for cue in cues)


def classify_session_turns(
    session_history: list[dict[str, Any]] | None,
    outcome: str = "success",
    style_note: str = "",
) -> TurnAttributionResult:
    """Chain per-turn inputs & notices to classify correction vs retry vs undo vs new_request vs uncertain."""
    turns = sanitize_session_history(session_history or [])
    turn_count = max(1, len(turns))
    note = sanitize_memory_text(style_note, 160)

    if len(turns) <= 1:
        single_instr = turns[0].get("instruction", "") if turns else ""
        combined = f"{single_instr} {note}".strip()
        if _has_any(combined, UNDO_CUES):
            return TurnAttributionResult("undo", 0.86, turn_count, sanitize_memory_text("单轮指令含撤销/还原意图"), False, "undo_cue")
        if outcome in ("wrong_text", "style_mismatch"):
            return TurnAttributionResult("correction", 0.84, turn_count, sanitize_memory_text(f"结果反馈为 {outcome}，归因为需纠错"), False, "defect_outcome")
        if outcome == "failed":
            return TurnAttributionResult("retry", 0.85, turn_count, "单轮生成失败，归因为重试场景", False, "failed_outcome")
        if _has_any(combined, CORRECTION_CUES):
            return TurnAttributionResult("correction", 0.78, turn_count, "单轮包含纠错或保护诉求", False, "correction_cue")
        return TurnAttributionResult("new_request", 0.88, turn_count, "单轮成功完成初始编辑需求", False, "single_success")

    prev = turns[-2]
    curr = turns[-1]
    curr_op = str(curr.get("operation", "")).strip().lower()
    if curr_op == "undo":
        return TurnAttributionResult(
            "undo", 0.95, turn_count,
            sanitize_memory_text(f"第 {turn_count} 轮客户端显式标记为撤销操作"),
            False, "structured_undo_op",
        )
    if curr_op in ("retry_same_model", "retry_switch_model"):
        return TurnAttributionResult(
            "retry", 0.93, turn_count,
            sanitize_memory_text(f"第 {turn_count} 轮客户端显式标记为重试（{curr_op}）"),
            False, "structured_retry_op",
        )
    prev_instr = str(prev.get("instruction", "")).strip()
    curr_instr = str(curr.get("instruction", "")).strip()
    prev_notice = str(prev.get("notice", "")).strip()
    curr_text = f"{curr_instr} {note}".strip()

    has_undo = _has_any(curr_text, UNDO_CUES)
    has_corr = _has_any(curr_text, CORRECTION_CUES)
    has_new = _has_any(curr_text, NEW_REQUEST_CUES)
    has_vague = curr_instr in VAGUE_CUES or (len(curr_instr) <= 4 and not has_undo and not has_corr and not has_new)

    similarity = SequenceMatcher(None, prev_instr.lower(), curr_instr.lower()).ratio() if prev_instr and curr_instr else 0.0
    model_switched = bool(prev.get("model") and curr.get("model") and prev.get("model") != curr.get("model"))
    prev_had_issue = bool(prev_notice) and any(k in prev_notice for k in ("差异", "失败", "超时", "不符", "错误", "退化"))

    if has_undo and not has_new:
        return TurnAttributionResult(
            "undo", 0.90, turn_count,
            sanitize_memory_text(f"第 {turn_count} 轮显式要求撤销/还原上一步"),
            False, "explicit_undo",
        )

    if has_corr and has_new:
        return TurnAttributionResult(
            "uncertain", 0.45, turn_count,
            sanitize_memory_text(f"第 {turn_count} 轮同时包含纠错与新增诉求，待人工核对"),
            True, "mixed_correction_and_new_request",
        )

    if has_vague:
        return TurnAttributionResult(
            "uncertain", 0.40, turn_count,
            sanitize_memory_text(f"第 {turn_count} 轮指令过于笼统，无法自动归因，待人工核对"),
            True, "vague_followup",
        )

    if has_corr or prev_had_issue or outcome in ("wrong_text", "style_mismatch"):
        return TurnAttributionResult(
            "correction", 0.88 if has_corr else 0.80, turn_count,
            sanitize_memory_text(f"第 {turn_count} 轮针对前序误改/瑕疵进行纠错"),
            False, "correction_detected",
        )

    if similarity >= 0.78 or (model_switched and similarity >= 0.55) or outcome == "failed":
        return TurnAttributionResult(
            "retry", 0.87, turn_count,
            sanitize_memory_text(f"第 {turn_count} 轮重复相近指令或换模型重试（相似度 {similarity:.2f}）"),
            False, "retry_detected",
        )

    if has_new or (outcome == "success" and similarity < 0.45):
        return TurnAttributionResult(
            "new_request", 0.84 if has_new else 0.76, turn_count,
            sanitize_memory_text(f"第 {turn_count} 轮在前序满意结果上追加新需求"),
            False, "additive_new_request",
        )

    return TurnAttributionResult(
        "uncertain", 0.50, turn_count,
        sanitize_memory_text(f"第 {turn_count} 轮与前序关系不明确，待人工核对"),
        True, "ambiguous_sequence",
    )


def _extract_keywords(scene: str, text: str) -> list[str]:
    cleaned = QUOTED_TEXT_PATTERN.sub(" ", sanitize_memory_text(text, 200)).lower()
    candidates = [
        "标志", "logo", "商标", "边缘", "阴影", "反光", "浮雕", "曲面", "包装", "背景",
        "残影", "纹理", "透视", "字体", "字重", "对齐", "小票", "招牌", "译图",
        "暖色", "主体", "比例", "高光",
    ]
    found: list[str] = []
    for kw in candidates:
        if kw in cleaned and kw not in found:
            found.append(kw)
    for group in SYNONYM_GROUPS:
        if any(term in cleaned for term in group):
            for term in group:
                if term not in found:
                    found.append(term)
    if scene not in found:
        found.insert(0, scene)
    return found[:12]


def extract_sanitized_memory(
    sample: dict[str, Any],
    attribution: TurnAttributionResult,
) -> dict[str, Any] | None:
    """Extract a PII-free, reusable lesson ONLY for opted-in, confirmed successful samples."""
    if not sample.get("allow_memory_reuse", False):
        return None
    if str(sample.get("status", "")) == "withdrawn":
        return None
    if attribution.needs_review or attribution.attribution in ("undo", "uncertain"):
        return None
    if str(sample.get("outcome", "")) != "success":
        return None

    scene = str(sample.get("scene_tag", "")).strip()
    if scene == "photo_local" or scene not in SCENE_DEFAULT_TITLES:
        return None

    agent = "photo" if scene in PHOTO_PROMPTS else "text"
    turns = sanitize_session_history(sample.get("session_history") or [])
    note = sanitize_memory_text(str(sample.get("style_note", "")), 120)
    last_instr = sanitize_memory_text(turns[-1].get("instruction", "") if turns else "", 120)
    # Strip quoted private literals so user-specific text is not stored in shared memory.
    generic_cue = QUOTED_TEXT_PATTERN.sub("目标区域", f"{last_instr} {note}".strip())
    generic_cue = sanitize_memory_text(generic_cue, 160)

    if attribution.attribution == "correction":
        lesson = sanitize_memory_text(
            f"在{SCENE_DEFAULT_TITLES[scene]}中，优先规避前序误改问题，明确约束：{generic_cue or '严格保护主体与非目标区域细节'}。",
            240,
        )
        avoid = sanitize_memory_text(f"避免忽略保护区或引发重复纠错（{generic_cue[:60]}）", 160)
    elif attribution.attribution == "retry":
        lesson = sanitize_memory_text(
            f"在{SCENE_DEFAULT_TITLES[scene]}中，首轮即明确材质、光影与边界约束，减少重试：{generic_cue or '保持自然融合与一致透视'}。",
            240,
        )
        avoid = "避免约束不足导致首轮生成不稳定或重复提交。"
    else:
        lesson = sanitize_memory_text(
            f"在{SCENE_DEFAULT_TITLES[scene]}中，保持已有正确区域并精准执行目标调整：{generic_cue or '保留未指定内容'}。",
            240,
        )
        avoid = "避免在追加效果时破坏已确认的主体与文字。"

    return {
        "agent": agent,
        "scene": scene,
        "attribution": attribution.attribution,
        "scope": "shared_sanitized",
        "title": SCENE_DEFAULT_TITLES[scene],
        "trigger_keywords": _extract_keywords(scene, f"{last_instr} {note}"),
        "lesson": lesson,
        "avoid_pitfall": avoid,
    }


def _conflicts_with_user(user_instruction: str, memory_text: str) -> bool:
    u = user_instruction.lower()
    m = memory_text.lower()
    for user_cues, mem_cues in CONFLICT_PAIRS:
        if any(uc in u for uc in user_cues) and any(mc in m for mc in mem_cues):
            return True
    return False


def retrieve_memories_for_prompt(
    memories: list[dict[str, Any]],
    agent: str,
    scene: str,
    user_instruction: str,
    max_results: int = 3,
    enabled: bool = True,
    viewer_user_id: str | None = None,
) -> tuple[list[dict[str, Any]], float]:
    """Filter, rank, and conflict-check memories locally; returns (items, elapsed_ms)."""
    started = time.perf_counter()
    if not enabled or not memories:
        return [], round((time.perf_counter() - started) * 1000.0, 3)

    query = (user_instruction or "").strip().lower()
    scored: list[tuple[float, dict[str, Any]]] = []
    for item in memories:
        if item.get("status", "active") != "active":
            continue
        if item.get("agent") != agent or item.get("scene") != scene:
            continue
        scope = item.get("scope", "shared_sanitized")
        if scope == "self_only" and (not viewer_user_id or item.get("owner_user_id") != viewer_user_id):
            continue
        lesson = sanitize_memory_text(str(item.get("lesson", "")), 240)
        avoid = sanitize_memory_text(str(item.get("avoid_pitfall", "")), 160)
        if not lesson or _conflicts_with_user(query, f"{lesson} {avoid}"):
            continue

        score = 1.0
        for kw in item.get("trigger_keywords") or []:
            kw_low = str(kw).strip().lower()
            if len(kw_low) >= 2 and kw_low in query:
                score += 2.0
        if item.get("attribution") == "correction":
            score += 0.5
        scored.append((score, {
            "id": item.get("id", ""),
            "scene": scene,
            "title": sanitize_memory_text(str(item.get("title", "")), 80),
            "lesson": lesson,
            "avoid_pitfall": avoid,
            "score": round(score, 2),
        }))

    scored.sort(key=lambda pair: pair[0], reverse=True)
    selected = [entry for _, entry in scored[:max(1, min(5, max_results))]]
    elapsed_ms = round((time.perf_counter() - started) * 1000.0, 3)
    return selected, elapsed_ms


def compose_prompt_with_memories(
    base_prompt: str,
    user_instruction: str,
    retrieved_memories: list[dict[str, Any]],
) -> str:
    """Append retrieved sanitized lessons below user instruction priority."""
    base = (base_prompt or "").strip()
    if not retrieved_memories:
        return base

    snippets: list[str] = []
    total_len = 0
    for mem in retrieved_memories[:3]:
        lesson = sanitize_memory_text(str(mem.get("lesson", "")), 120)
        if not lesson or _conflicts_with_user(user_instruction, lesson):
            continue
        if total_len + len(lesson) > 240:
            break
        snippets.append(f"- {lesson}")
        total_len += len(lesson)

    if not snippets:
        return base

    block = (
        "【历史经验参考（仅作辅助，若与当前用户指令冲突以当前用户指令为准）】\n"
        + "\n".join(snippets)
    )
    return f"{base}\n{block}" if base else block
