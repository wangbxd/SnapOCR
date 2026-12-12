# SnapOCR V0.6.0 后台批量评测与防退化流水线 (`tools/eval_agent/`)

本目录仅供后台评测与策略晋级使用，**不会打包进入 iOS / Android 客户端安装包**。

## 依赖安装（锁定版本）

```bash
pip install -r tools/eval_agent/requirements.txt
```

- `opencv-python-headless==4.10.0.84`
- `scikit-image==0.24.0`
- `numpy==1.26.4`
- `Pillow==10.4.0`

> 升级依赖前请先在固定样本集上复现基线报告并记录回退版本（遵循 `docs/V0.5.1-plan.md` 与 `AGENTS.md`）。

## 运行方式

```bash
python tools/eval_agent/run_eval.py \
  --baseline-manifest baseline.json \
  --candidate-manifest candidate.json \
  --baseline-version 2026.12.1 \
  --candidate-version 2026.12.2 \
  --out-md report.md \
  --out-json report.json
```

通过人工抽检确认后，附加 `--human-reviewed` 生成可晋级审批结果；任一场景出现综合分退化、非目标区 SSIM 退化或样本不足时，该场景自动保持 `KEEP_OLD`。

## 运行单元测试

```bash
python -m unittest discover -s tools/eval_agent -p "test_*.py" -v
```


## 自动巡检与 DeepSeek 智能归纳（`auto_tune.py`）

- 对应工作流：`.github/workflows/agent-policy-auto-tune.yml`（每天定时巡检，也支持在 GitHub Actions 手动点击 `Run workflow` 触发）。
- 当任一场景在 `public.snapocr_eval_samples` 中积攒的 `pending_review` 样本达到阈值（默认 `5` 条）时：
  - 若在 GitHub Secrets 配置了 `DEEPSEEK_API_KEY`，则调用 `deepseek-chat`（仅发送脱敏文本摘要，不发图片）归纳共性问题并生成候选场景策略 JSON；
  - 若未配置 Key，则自动降级为内置零成本规则调优。
- 严格通过白名单与范围校验后写入 `snapocr_agent_policies`，**默认发布到 `canary_invited`（受邀灰度）**（绝不跳过人工验证直接覆盖 `production`）。
