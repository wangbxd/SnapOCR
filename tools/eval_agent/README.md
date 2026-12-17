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


## V0.7.3 事件队列与定时补偿

先读 [部署与回退](../../docs/V0.7.3-plan.md)。先安装 worker-requirements.txt。监听进程和补偿任务共用数据库领取接口，均不支持命令行覆盖场景门槛。管理员在 App 的学习中心调整。手动 dry-run 不写库但可能计费。

## V0.7.2 离线对照输入

运行完整单测需要安装 pg8000 和 requirements.txt。两份清单使用相同且唯一的 sample_id 配对，若生成记录 ID 不同则另传共同的 pair_id。仅使用获授权、独立留出的 approved 验收样本。原图字节、场景、编辑框、原文与目标必须一致。若提供 model、parameters、instruction、mask_hash，也必须相同。缺失可选字段时工具无法证明模型和参数一致，人工验收需补查。输出 verified_pairs。报告中的 split_counts 仅描述分组，实际评分使用传入的整份固定验收集。禁止将调优集混入。此工具不会请求模型或发布策略。

## V0.7.4 真实配对实测

使用独立固定集和后台进程。先按 [版本方案](../../docs/V0.7.4-plan.md) 完成素材授权、预算和隔离库准备。合成固定集由 make_comparison_fixtures.py 本地生成。启用百炼付费生成使用既有 DASHSCOPE_API_KEY 和独立评测额度配置。

V0.8.7 起，管理员保存实测开关、预算与有效期即可。没有私有固定集的配置由后台生成并固定合成集 SHA-256。已有私有集仍使用原目录。调优模型记录本批采用的样本索引，云端评测只处理云端策略草稿。部署和验证见 [V0.8.7 方案](../../docs/V0.8.7-plan.md)。
