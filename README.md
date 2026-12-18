# SnapOCR - iOS 与 Android 拍照识字

使用 Apple Vision（iOS）与 Google ML Kit（Android）离线识别简体中文、繁体中文与英文。

## 功能特性

- **拍照识图与相册选图**：调用系统相机拍照或从相册选图，自动识别图中文字与精确位置
- **离线高精度 OCR**：基于系统原生 `Vision` 框架（`VNRecognizeTextRequest`），支持简体中文、繁体中文与英文
- **图片原位改字（修图）**：点击图片上的任意文字框（如 `3556` → `3557`），自动采样背景擦除原字、自动匹配原字颜色与字号，支持字号/粗细/颜色/位置微调、撤销、还原与保存到相册
- **多模型 AI 接入（DeepSeek / 豆包 / ChatGPT / 通义万相）**：
  - 内置 AI 设置页，API Key 通过 iOS Keychain 安全加密保存
  - 文本助手：一键对识别结果进行纠错润色、中英互译、提炼总结、排版整理
  - AI 无痕精修：使用通义万相、豆包 Seedream 或 OpenAI 对局部参考图重绘，按差异蒙版羽化回贴。可开启视觉风格诊断。
  - 本地极速修图：自动匹配字重、描边和斜度。关闭自动匹配可手动调整。

## v0.8.8

双端 `1.7.8`（构建号 `40`）新增消除笔整区建议、可滚动的 AI 对话历史和可选的脱敏操作选区。双端安装包已发布。[Android 下载](https://github.com/wangbxd/SnapOCR/releases/download/v0.8.8/SnapOCR-Android.apk) · [iOS 下载](https://github.com/wangbxd/SnapOCR/releases/download/v0.8.8/SnapOCR.ipa) · [更新说明](docs/releases/v0.8.8.md)

## v0.8.7

双端 `1.7.7`（构建号 `39`）取消手填固定集 SHA-256。后台自动准备云端固定测试集，并筛选参与调优的授权样本。Android 已发布，iOS IPA 待补挂。[Android 下载](https://github.com/wangbxd/SnapOCR/releases/download/v0.8.7/SnapOCR-Android.apk) · [更新说明](docs/releases/v0.8.7.md) · [开发交接](docs/V0.8.7-handoff.md)

## v0.8.6

双端 `1.7.6`（构建号 `38`）新增「我的 → 离线引擎与字体包管理」。离线资源页已有 Android ONNX 和下载清单，iOS 模型和字体待托管。[下载与更新说明](https://github.com/wangbxd/SnapOCR/releases/tag/v0.8.6) · [版本方案](docs/V0.8.6-plan.md)

## v0.8.5

双端 `1.7.5`（构建号 `37`）完成 V0.8.2–V0.8.5 全量本地算法自动进化路线图收官：新增零主包膨胀的离线神经引擎与 3500 字印刷体子集字库按需下载管理器（SHA-256 强制校验），接入 iOS CoreML LaMa-Dilated 局部推理、Android 可选 ONNX 调度及 `PatchMatch vs LaMa` 策略智能分流。[下载与更新说明](https://github.com/wangbxd/SnapOCR/releases/tag/v0.8.5) · [版本方案](docs/V0.8.5-plan.md)

## v0.8.4

双端 `1.7.4`（构建号 `36`）升级双端本地克隆图章为距离场余弦柔边 + 局部亮度匹配克隆，并新增 `doc_scan` 学习队列与 `doc_params` 远程热更新协议（切边置信度、增强/黑白滤镜与拉普拉斯画质校验阈值）。[下载与更新说明](https://github.com/wangbxd/SnapOCR/releases/tag/v0.8.4) · [版本方案](docs/V0.8.4-plan.md)

## v0.8.3

双端 `1.7.3`（构建号 `35`）新增 `ocr_post` 学习队列与 `ocr_params` 远程热更新，实现行尾伪字清洗、散碎字过滤、场景词典、本地自动字重/底纹门槛及离线全图翻译排版全量参数化与离线防误删闸门。[下载与更新说明](https://github.com/wangbxd/SnapOCR/releases/tag/v0.8.3) · [版本方案](docs/V0.8.3-plan.md)

## v0.8.2

双端 `1.7.2`（构建号 `34`）打通 `photo_local` 学习队列，后台调优前注入核心摘要与历史成功/失败经验防遗忘，新增零成本 `local_offline_eval.py` 离线防退化闸门与 `check_queue.py --health-report` 健康告警。[下载与更新说明](https://github.com/wangbxd/SnapOCR/releases/tag/v0.8.2) · [版本方案](docs/V0.8.2-plan.md)

## v0.8.1

双端 `1.7.1`（构建号 `33`）升级本地消除笔为 ROI Masked PatchMatch 纹理合成，本地原位改字接入低频光照梯度融合与 `LocalRenderParams` 远程热更新协议。[下载与更新说明](https://github.com/wangbxd/SnapOCR/releases/tag/v0.8.1) · [版本方案](docs/V0.8.1-plan.md)

## v0.7.8

双端 1.6.8（30）支持管理员在手机端直接开关百炼生图对照实测并配置人民币预算上限。[下载与更新说明](https://github.com/wangbxd/SnapOCR/releases/tag/v0.7.8)

## v0.7.7

双端 1.6.7（29）新增管理员纳管后台 AI 模型与 Vault 密钥、`auto_tune` 全链路贯通及 CI 优化。[下载与更新说明](https://github.com/wangbxd/SnapOCR/releases/tag/v0.7.7) · [版本方案](docs/V0.7.7-plan.md)

## v0.7.6

双端 1.6.6（28）新增双 Agent 混合增量学习、典型失败经验库、核心摘要与专项/全局复盘。[下载与更新说明](https://github.com/wangbxd/SnapOCR/releases/tag/v0.7.6) · [版本方案](docs/V0.7.6-plan.md)

## v0.7.5

双端 1.6.5（27）新增多轮纠错归因、脱敏成功案例记忆库、相似案例安全检索与撤回清理。[下载与更新说明](https://github.com/wangbxd/SnapOCR/releases/tag/v0.7.5) · [版本方案](docs/V0.7.5-plan.md)

## v0.7.4

双端 1.6.4（26）新增策略配对实测、学习中心盲评与灰度准入。[下载与更新说明](https://github.com/wangbxd/SnapOCR/releases/tag/v0.7.4) · [版本方案](docs/V0.7.4-plan.md)

## v0.7.3

双端 1.6.3（25）新增双 Agent 独立灰度与回滚、学习中心、受邀反馈及可配置的场景门槛。[下载与更新说明](https://github.com/wangbxd/SnapOCR/releases/tag/v0.7.3)

## v0.7.2

双端 1.6.2（构建号 24）支持自动判断和手选改字场景，贡献沿用结果场景。后台修复调优样本遗漏与测试依赖缺失，新增离线配对校验。[下载与更新说明](https://github.com/wangbxd/SnapOCR/releases/tag/v0.7.2)

## v0.7.1

新增图片编辑工作台，可离线消除、克隆、涂鸦、添加文字、调色与调整画布。AI 整图精修可基于上一轮结果继续生成，支持局部替换、换背景、修改画廊和受邀脱敏贡献。双端版本 `1.6.1`（构建号 `23`）。[下载与更新说明](https://github.com/wangbxd/SnapOCR/releases/tag/v0.7.1)

## v0.5.8

修复阿里云百炼 `wan2.7-image` 接口报错与 `qwen-image-3.0-pro` 超时（切至异步任务轮询），细化欠费/余额不足提示并支持直达官方账单；AI 中心模块化重塑并支持 DeepSeek 自动余额展示，修图选单仅列近期兼容模型；修复整图精修推荐提示词误触全选并支持单条删除；「我的」页面精简顶部金黄色 `VIP` 徽章，新增原地展开的「心情与音乐」下拉面板（联动本机音乐 App、切回自动解析歌名并匹配本地试听播放）；iOS 作品画廊移至首页底部支持展开/收起及长按单项上传/云端删除；开屏跳过按钮下移放大并换装全新水晶三棱镜 AppIcon。双端版本 `1.4.8`（构建号 `19`）。[下载与更新说明](https://github.com/wangbxd/SnapOCR/releases/tag/v0.5.8)

## v0.5.7

修复 iPhone 输入遮挡和局部删字后的留空。整图精修可接续局部修改，支持逐版图片历史、会话内换模型重试和一键填入修改建议。文字提取已放进图片改字画布。全图翻译支持页内选模型、分段替换、译图续改和原图与译图对照保存。iOS 作品画廊可按项手动同步并删除云端副本。双端版本 `1.4.7`（构建号 `18`）。[下载与更新说明](https://github.com/wangbxd/SnapOCR/releases/tag/v0.5.7)

## v0.5.6

全图翻译移除「柔和覆盖」并保留「清爽对照 / AI 无痕译图」、修复顶部按钮折行并新增内联 AI 服务商与模型选择；AI 模型配置改为按需排查、默认隐藏旧日期快照并支持关键词搜索与 6 大类全模型校验；适配阿里云百炼 `qwen-image-*` 多模态修图接口；修复 iPhone 广色域/HDR 与裁剪图「图片合成失败」；全 App 输入框增加键盘确认按钮并修复按钮图标。双端版本 `1.4.6`（构建号 `17`）。 [下载与更新说明](https://github.com/wangbxd/SnapOCR/releases/tag/v0.5.6)

## v0.5.5

原位改字改为弹窗内直接发起并展示 AI 精修结果（底部固定操作栏，不再跳回黑底画布），OCR 回读有差异时保留 AI 候选图供肉眼核对；全图翻译去除黑块遮盖、新增「AI 无痕译图」、修复离线翻译按钮锁定与重复弹窗并支持「新会话」；通义万相（阿里云百炼）接口地址改为自动匹配并支持拉取全量模型、按语言/视觉/修图/语音/向量五大类单独查询开通状态；内置 4 个 720p 离线 MP4 教程视频与自选外部浏览器打开；全 App 所有 AI 请求统一配备实时线性进度条与取消按钮。双端版本 `1.4.5`（构建号 `16`）。 [下载与更新说明](https://github.com/wangbxd/SnapOCR/releases/tag/v0.5.5)

## v0.5.4

图片改字与全图翻译新增手动裁剪与 90° 旋转；全图翻译与 Vision OCR 升级为 14 种语言自动检测与互换；缩短 AI 请求超时并增加取消按钮；AI 配置页下拉框仅展示已开通文本模型，并支持单独查询任意模型开通状态。双端版本 `1.4.4`（构建号 `15`）。 [下载与更新说明](https://github.com/wangbxd/SnapOCR/releases/tag/v0.5.4)

## v0.5.3

iOS 最低支持版本升级至 iOS 18.0，离线翻译切换为 Apple 原生 `Translation` 框架（移除 ML Kit，IPA 体积从 ~17.8 MiB 瘦身至 ~5.5 MiB）；修复豆包 `sequential_image_generation` HTTP 400 与报错后画布卡死；重构「我的」页面（黑金卡置顶、独立「修图偏好与同步」二级页、头像与昵称云端同步）；「最近作品画廊」接入 Supabase 云端同步。双端版本 `1.4.3`（构建号 `14`）。 [下载与更新说明](https://github.com/wangbxd/SnapOCR/releases/tag/v0.5.3)

## v0.5.2

修复 iPhone 首次拍照误开相册的问题。全图翻译支持中英双向离线翻译、原译对照、保存译图副本及可选 AI 翻译。首次离线翻译需通过 Wi-Fi 下载语言包。双端版本 `1.4.2`（构建号 `13`）。 [下载与更新说明](https://github.com/wangbxd/SnapOCR/releases/tag/v0.5.2)

## v0.5.1

恢复大陆手机号短信注册、重置密码和密码登录。已授权的修图偏好可随账号在 iOS 和 Android 间恢复。双端版本 `1.4.1`（构建号 `12`）。 [下载与更新说明](https://github.com/wangbxd/SnapOCR/releases/tag/v0.5.1)

## v0.5.0

iOS 与 Android 安装包均已发布。 [下载与更新说明](https://github.com/wangbxd/SnapOCR/releases/tag/v0.5.0)

改字结果支持 OCR 回读、失败重绘和人工确认，可对比原图、按样式要求再试。改字反馈可在工作台查看。登录后可在「我的」选择同步模型和样式偏好，同一账号换设备时可恢复。

双端版本 `1.4.0`（构建号 `11`）。配置通义万相时，使用北京地域的百炼 API Key。使用工作空间域名时，将接口地址填为 `https://<WorkspaceId>.cn-beijing.maas.aliyuncs.com/compatible-mode/v1`。

## 环境要求

- macOS + Xcode 16.0 及以上
- iOS 18.0 及以上（离线全图翻译使用苹果系统原生 `Translation` 框架；相机功能需在真机运行，模拟器可使用相册选图）
- Android 7.0（API 24）及以上

## 文档

- [AI 交接与开发指南 (AGENTS.md)](AGENTS.md)
- [V0.6.0 规划方案（轻量编排 Agent 样本贡献 / 批量评测 / 远程策略）](docs/V0.6.0-plan.md)与[开工指南](docs/V0.6.0-handoff.md)
- [V0.5.8 百炼修图修复、AI 中心模块化与个人中心/视觉升级方案](docs/V0.5.8-plan.md)与[开发交接](docs/V0.5.8-handoff.md)
- [V0.5.7 整图精修、译图会话与作品同步方案](docs/V0.5.7-plan.md)与[开发交接](docs/V0.5.7-handoff.md)
- [V0.5.6 模型智能筛选、qwen-image 路由与交互精修方案](docs/V0.5.6-plan.md)与[开发交接](docs/V0.5.6-handoff.md)
- [V0.5.5 弹窗直出 AI 精修、全图 AI 译图、分类查模型与进度条方案](docs/V0.5.5-plan.md)与[开发交接](docs/V0.5.5-handoff.md)
- [V0.5.4 手动裁剪、14 语种翻译与已开通模型筛选方案](docs/V0.5.4-plan.md)与[开发交接](docs/V0.5.4-handoff.md)
- [V0.5.3 iOS 18 原生翻译瘦身与云端作品画廊方案](docs/V0.5.3-plan.md)与[开发交接](docs/V0.5.3-handoff.md)
- [V0.5.2 全图翻译方案](docs/V0.5.2-plan.md)与[开发交接](docs/V0.5.2-handoff.md)
- [V0.5.1 共享 Agent 改进与跨设备个人偏好](docs/V0.5.1-plan.md)
- [V0.5.0 高保真原位改字方案](docs/V0.5.0-plan.md)
- [V0.4.1 Google 一键登录与免短信认证方案](docs/V0.4.1-plan.md)
- [V0.4.0 旗舰视觉升级方案（暗房画布/对比滑块/黑金卡/作品画廊）](docs/V0.4.0-plan.md)
- [V0.3.1 登录注册拆分与 3D 图标方案](docs/V0.3.1-plan.md)
- [V0.3.0 安卓端同步方案](docs/V0.3.0-android-plan.md)
- [V0.2.1 云端认证开箱即用方案](docs/V0.2.1-plan.md)
- [Supabase 保活、备份与阿里云短信对接指南](docs/supabase-aliyun-setup.md)
- [V0.2.0 艺术字、内嵌教程与用户中心方案](docs/V0.2.0-plan.md)
- [V0.1.3 专业修图、实时拉取模型与教程方案](docs/V0.1.3-plan.md)
- [V0.1.2 交互与开屏体验升级方案](docs/V0.1.2-plan.md)
- [V0.1.1 体验优化方案](docs/V0.1.1-plan.md)
- [V0.1 项目介绍与实施方案](docs/V0.1-plan.md)

## 运行方式

1. 直接用 Xcode 打开 `SnapOCR.xcodeproj`（iOS 18.0+ 无需 CocoaPods，离线翻译由系统原生 `Translation` 提供）
2. 在 Signing & Capabilities 中选择你的 Apple Developer Team
3. 连接 iPhone 真机或选择模拟器，点击 Run 运行
