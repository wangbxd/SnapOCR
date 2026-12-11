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

## v0.5.2

修复 iPhone 首次拍照误开相册的问题。全图翻译支持中英双向离线翻译、原译对照、保存译图副本及可选 AI 翻译。首次离线翻译需通过 Wi-Fi 下载语言包。双端版本 `1.4.2`（构建号 `13`）。 [下载与更新说明](https://github.com/wangbxd/SnapOCR/releases/tag/v0.5.2)

## v0.5.1

恢复大陆手机号短信注册、重置密码和密码登录。已授权的修图偏好可随账号在 iOS 和 Android 间恢复。双端版本 `1.4.1`（构建号 `12`）。 [下载与更新说明](https://github.com/wangbxd/SnapOCR/releases/tag/v0.5.1)

## v0.5.0

iOS 与 Android 安装包均已发布。 [下载与更新说明](https://github.com/wangbxd/SnapOCR/releases/tag/v0.5.0)

改字结果支持 OCR 回读、失败重绘和人工确认，可对比原图、按样式要求再试。改字反馈可在工作台查看。登录后可在「我的」选择同步模型和样式偏好，同一账号换设备时可恢复。

双端版本 `1.4.0`（构建号 `11`）。配置通义万相时，使用北京地域的百炼 API Key。使用工作空间域名时，将接口地址填为 `https://<WorkspaceId>.cn-beijing.maas.aliyuncs.com/compatible-mode/v1`。

## 环境要求

- macOS + Xcode 15.0 及以上
- iOS 16.0 及以上（相机功能需在真机运行，模拟器可使用相册选图）

## 文档

- [AI 交接与开发指南 (AGENTS.md)](AGENTS.md)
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

1. 在仓库根目录运行 `pod install`，然后用 Xcode 打开 `SnapOCR.xcworkspace`
   V0.5.2 全图翻译的离线路径由 Google Translate 提供语言模型，通过 ML Kit 在设备执行。参见[端侧翻译说明](https://developers.google.com/ml-kit/language/translation)。
2. 在 Signing & Capabilities 中选择你的 Apple Developer Team
3. 连接 iPhone 真机或选择模拟器，点击 Run 运行
