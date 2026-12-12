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
