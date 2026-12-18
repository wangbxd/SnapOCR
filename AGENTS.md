# AGENTS.md — SnapOCR 项目开发与交接指南

> 本文件供任意 AI 助手或新会话快速上手 **SnapOCR** 项目。开始修改代码前请先通读本文件。

### 新会话通用开工提示词

> 请先通读 SnapOCR 仓库根目录的 `AGENTS.md`。从第 7 节「待处理事项与下一阶段交接」找到本次要开发版本的方案和交接文档，核对目标版本与分支，再按对应版本的开工指令继续。如果当前分支和文档中的版本不一致，先核对本次任务的目标版本，再修改代码。开发期间遵守[设计变更与文档同步](#设计变更与文档同步)。

---

## 1. 项目概览

- **项目名称**：SnapOCR（应用显示名：`拍照识字`）
- **平台与技术栈**：
  - **iOS 端**：iOS 18.0+，Swift 5，SwiftUI，Apple 原生 `Vision` / `Translation` / `AVKit` / `CoreGraphics` / `Security (Keychain)`，零第三方 CocoaPods 依赖（IPA 约 6 MiB）。
  - **Android 端（`android/`）**：Android 7.0+ (API 24+)，Kotlin，Jetpack Compose (Material 3)，Google ML Kit 离线中文 OCR（`text-recognition-chinese`），与 iOS 端共用同一套 Supabase 云端账号体系与 GitHub Releases 自动打包流程（`SnapOCR-Android.apk`）。
- **GitHub 仓库**：`https://github.com/wangbxd/SnapOCR`（SSH：`git@github.com:wangbxd/SnapOCR.git`）
- **核心功能**：
  1. **拍照识字 & 相册选图**：基于 `VNRecognizeTextRequest`（`.accurate` + `zh-Hans`/`zh-Hant`/`en-US` + 语言纠错）离线识别文字及精确坐标（`boundingBox`）。
  2. **图片原位改字（修图）**：在图片上叠加可点击的识别热区框，点击图中任意文字（如 `3556` → `3557`）即可原位替换，支持：
     - **本地极速修图（`LocalImageTextEditor`）**：离线像素级采样文字上下边缘背景色（纯色/渐变 + 边缘羽化）擦除原字，自动提取原字前景色与字号，支持字号缩放、字重、自定义颜色、X/Y 偏移微调、单步撤销、还原原图与保存到相册。
     - **AI 无痕精修（`AIImageTextEditor`）**：根据 `boundingBox` 自动生成局部重绘蒙版（Mask），调用豆包（火山引擎 SeedEdit）或 ChatGPT（`gpt-image-1` `/v1/images/edits`）进行云端局部重绘。
  3. **多模型 AI 接入**：内置 **DeepSeek / 豆包（火山引擎 Ark）/ ChatGPT（OpenAI）/ 自定义 OpenAI 兼容接口**，API Key 通过 iOS Keychain 安全存储；文字提取页支持一键 **纠错润色 / 中英互译 / 提炼总结 / 排版整理**。

---

## 2. 开发环境与重要约束（必读）

1. **本地环境为 Windows（无 Xcode）**：
   - 本地无法直接运行 `xcodebuild`，所有编译校验与 `.ipa` 打包均由 **GitHub Actions（`macos-latest`）** 自动完成。
   - **每次修改代码并推送后，请检查 GitHub Actions 编译结果**：`https://github.com/wangbxd/SnapOCR/actions`
2. **Git 推送方式**：
   - 本机已配置 SSH 免密推送（`origin` = `git@github.com:wangbxd/SnapOCR.git`），**不要把远程地址改成 HTTPS**。
3. **新增/删除/重命名文件必做事项**：
   - 本项目使用原生 `SnapOCR.xcodeproj/project.pbxproj`（非 XcodeGen 自动生成）。
   - **每当新增、删除或移动 `.swift` / 资源文件时，必须同步更新 `SnapOCR.xcodeproj/project.pbxproj`** 中的 `PBXFileReference`、`PBXBuildFile`、`PBXGroup` 与 `PBXSourcesBuildPhase`，否则云端 Xcode 不会编译新文件！
4. **已踩过的编译坑点（避免重犯）**：
   - 使用 `ObservableObject` / `@Published` 的文件必须显式 `import Combine`（不能只 `import Foundation`）。
   - SwiftUI `.foregroundStyle` 三元表达式混用 `.secondary` 和颜色时，必须显式写 `Color.secondary : Color.orange`，避免与 `HierarchicalShapeStyle` 类型冲突。
   - GitHub Actions 使用 `runs-on: macos-latest`（Apple Silicon 免费标准机池，替代易排队超时的 `macos-15-intel`）。YAML 中 `run: |` 多行内容必须保持缩进。
   - API Key 严禁硬编码到代码或提交到 Git，必须通过 `KeychainStore` 在真机运行期读写。
5. **分支开发强制规范（必遵守）**：
   - **禁止直接在 `main` 分支开发功能代码**。
   - 每次新版本或新需求开发，**必须先从 `main` 切出独立版本分支**（命名如 `V0.3.2`、`V0.4.0`），在独立分支上完成需求文档更新、编码、提交推送与 CI 编译验证，确认无误后再合并回 `main` 分支，最后在 `main` 上打 `v*` 标签推送触发 GitHub Releases 正式发版。

### 设计变更与文档同步

1. 开工先从第 7 节找到当前版本的方案和交接文档，再核对当前分支与实现。开始新版本时，在版本分支创建或更新对应的 `docs/V<版本>-plan.md`，并把第 7 节的入口指向新方案与已有的交接文档。
2. **每次变更设计都在同一次交付中更新对应版本的方案。** 涵盖用户流程、核心架构、数据或接口、隐私与授权、关键依赖、验收标准等设计变动。记录改动、原因、影响范围和验收方式。交付时核对文档与实际实现，注明待实现或待验证的事项。
3. 设计变动涉及开工顺序、已知问题或验证方式时，同步更新该版本的交接文档及开工提示词。跨版本继续适用的约定和文档入口更新在 `AGENTS.md`，详细设计留在版本方案中。

---

## 3. 目录结构与文件索引

```text
d:\app\
├── AGENTS.md                              # 本文件（AI 交接与开发规范）
├── README.md                              # 项目说明文档
├── docs/
│   ├── V0.1-plan.md                       # V0.1 需求与技术方案文档
│   ├── V0.1.1-plan.md                     # V0.1.1 自然度融合、AppIcon 与 AI 入口方案
│   ├── V0.1.2-plan.md                     # V0.1.2 AI 设置清晰化、实时分屏预览与 3s 开屏页
│   ├── V0.1.3-plan.md                     # V0.1.3 实时拉取模型、专业修图与 API Key 教程
│   ├── V0.2.0-plan.md                     # V0.2.0 内嵌教程、全屏缩放、艺术字与用户中心
│   ├── V0.2.1-plan.md                     # V0.2.1 Supabase 开箱即用与 6 位邮箱/短信认证
│   ├── V0.3.0-android-plan.md             # V0.3.0 安卓端同步与底部 3 Tab 工作台重构方案
│   ├── V0.3.1-plan.md                     # V0.3.1 登录/注册拆分与趣味 3D AppIcon 方案
│   ├── V0.4.0-plan.md                     # V0.4.0 暗房画布、Before/After 对比滑块、黑金 VIP 卡与作品画廊
│   ├── V0.4.1-plan.md                     # V0.4.1 Google 一键登录（Supabase OAuth）与免短信精简方案
│   ├── V0.5.0-plan.md                     # V0.5.0 高保真原位改字（双端局部重绘与离线样式匹配）
│   ├── V0.5.2-plan.md                     # V0.5.2 拍照入口修复与全图翻译方案
│   ├── V0.5.2-handoff.md                  # V0.5.2 开工指令与真机验收
│   ├── V0.5.3-plan.md                     # V0.5.3 iOS 18 原生翻译瘦身、修图修复与云端作品画廊
│   ├── V0.5.3-handoff.md                  # V0.5.3 开发交接
│   ├── V0.5.4-plan.md                     # V0.5.4 手动裁剪、14 语种全图翻译、超时优化与已开通模型筛选
│   ├── V0.5.4-handoff.md                  # V0.5.4 开发交接
│   ├── V0.5.5-plan.md                     # V0.5.5 弹窗直出 AI 精修、AI 无痕译图、分类查模型与进度条
│   ├── V0.5.5-handoff.md                  # V0.5.5 开发交接与新会话开工指令
│   ├── V0.5.6-plan.md                     # V0.5.6 模型智能筛选、qwen-image 路由、合成修复与交互精修
│   ├── V0.5.6-handoff.md                  # V0.5.6 开发交接与新会话开工指令
│   ├── V0.5.7-plan.md                     # V0.5.7 维护计划
│   ├── V0.5.7-handoff.md                  # V0.5.7 开发交接
│   ├── V0.5.8-plan.md                     # V0.5.8 百炼修图、AI 中心和画廊操作
│   ├── V0.5.8-handoff.md                  # V0.5.8 开发交接
│   ├── V0.6.0-plan.md                     # V0.6.0 预置方案：轻量编排 Agent 数据闭环（样本贡献/批量评测/远程策略）
│   ├── V0.6.0-handoff.md                  # V0.6.0 开工指南与新会话指令
│   ├── V0.7.0-plan.md                     # V0.7.0 技术方案：我的文档与证件扫描（多页 PDF/1:1 拼版/防盗用水印/隐私锁）
│   ├── V0.7.0-handoff.md                  # V0.7.0 开发交接与分阶段开工指南
│   ├── V0.7.1-plan.md                     # 图片编辑与 Agent 扩展方案（待真机验收）
│   ├── V0.8.1-plan.md                     # V0.8.1 Phase 1 本地 PatchMatch 消除笔、光照融合与 local_params
│   ├── V0.8.2-plan.md                     # V0.8.2 Agent 自动化底座加固、photo_local 队列与离线防退化闸门
│   ├── V0.8.3-plan.md                     # V0.8.3 本地 OCR 后处理、场景路由与离线译图自动进化
│   ├── V0.8.4-plan.md                     # V0.8.4 文档/证件扫描参数化与柔边亮度匹配克隆图章
│   ├── V0.8.5-plan.md                     # V0.8.5 端侧轻量 LaMa 离线消除按需下载、智能分流与子集化字体
│   ├── LOCAL-AUTO-EVOLUTION-ROADMAP.md    # V0.8.2–V0.8.5 全量本地算法自动进化路线图（已全部完成）
│   ├── AGENT-UPGRADE.md                   # 双 Agent 长期升级与维护手册
│   ├── V0.5.1-plan.md                     # V0.5.1 样本贡献、批量评测、全局策略与个人偏好
│   ├── V0.5.1-handoff.md                  # V0.5.1 开发入口、已知问题、验收和新对话指令
│   ├── releases/v0.8.5.md                 # V0.8.5 双端发布说明（端侧 LaMa 离线引擎与智能分流）
│   ├── releases/v0.8.4.md                 # V0.8.4 双端发布说明（文档扫描参数化与柔边克隆图章）
│   ├── releases/v0.8.3.md                 # V0.8.3 双端发布说明（OCR 后处理与离线译图自动进化）
│   ├── releases/v0.8.2.md                 # V0.8.2 双端发布说明（Agent 底座加固与 photo_local 闭环）
│   ├── releases/v0.8.1.md                 # V0.8.1 双端发布说明（Phase 1 本地 PatchMatch 与光照融合）
│   ├── releases/v0.7.1.md                 # V0.7.1 双端图片编辑与多轮 AI 修图发布说明
│   ├── releases/v0.7.0.md                 # V0.7.0 双端共用 Release 说明（我的文档与证件扫描）
│   ├── releases/v0.6.1.md                 # V0.6.1 双端共用 Release 说明（会话历史 + 百炼 qwen-vl-max 图文复盘）
│   ├── releases/v0.6.0.md                 # V0.6.0 双端共用 Release 说明（轻量编排 Agent 数据闭环 + 管理员控制台）
│   ├── releases/v0.5.7.md                 # V0.5.7 双端共用 Release 说明
│   ├── releases/v0.5.6.md                 # V0.5.6 双端共用 Release 说明
│   ├── releases/v0.5.5.md                 # V0.5.5 双端共用 Release 说明
│   ├── releases/v0.5.4.md                 # V0.5.4 双端共用 Release 说明
│   ├── releases/v0.5.3.md                 # V0.5.3 双端共用 Release 说明
│   ├── releases/v0.5.2.md                 # V0.5.2 双端共用 Release 说明
│   ├── releases/v0.5.1.md                 # V0.5.1 双端共用 Release 说明
│   ├── releases/v0.5.0.md                 # V0.5.0 双端共用 Release 说明
│   └── supabase-aliyun-setup.md           # Supabase 保活、备份与阿里云短信完整对接手册
├── .env.local                             # 仅本机存放（已 gitignore，含 DB 密码/SMTP 授权码/阿里云 Key/Google OAuth Secret，严禁提交 Git）
├── .github/workflows/
│   ├── ios-build.yml                      # macOS 自动编译、打 SnapOCR.ipa、tag 自动发 GitHub Release
│   ├── android-build.yml                  # Ubuntu 自动编译、打 SnapOCR-Android.apk、tag 自动附到 GitHub Release
│   ├── agent-policy-auto-tune.yml         # 定时补偿学习队列，门槛由管理员在双端学习中心按场景配置
│   ├── supabase-keepalive.yml             # 每 3 天自动 ping Supabase 防止 Free 版 7 天休眠
│   └── supabase-backup.yml                # 每周日自动 pg_dump 导出备份（支持 AES-256 加密，留存 90 天）
├── tools/eval_agent/                      # 后台 Python 批量评测（SSIM/OpenCV/防退化闸门）与百炼/DeepSeek 自动调优（不进客户端安装包）
├── android/                               # Android 端工程（Kotlin + Jetpack Compose + ML Kit 离线中文 OCR）
├── supabase/functions/send-aliyun-sms/
│   └── index.ts                           # Supabase Send SMS Hook 边缘函数，直连阿里云号码认证（Dypnsapi）
├── SnapOCR.xcodeproj/
│   └── project.pbxproj                    # Xcode 工程文件（增删文件必须同步维护）
└── SnapOCR/
    ├── SnapOCRApp.swift                   # App 入口
    ├── ContentView.swift                  # 主界面（图片改字 / 文字提取 双模式切换、AI 文本助手、相册保存）
    ├── Info.plist                         # 权限声明（相机、相册读取、相册写入）
    ├── Models/
    │   ├── RecognizedTextBlock.swift      # 识别文字块模型（Vision 坐标、倾角、逐字 charBoxes）、8 种艺术字与特效样式
    │   ├── AIProviderConfig.swift         # DeepSeek / 豆包 / ChatGPT / 自定义配置与 AIProviderStore
    │   ├── UserAccount.swift              # 用户模型、手机号/邮箱登录方式、会员等级占位、后端模式
    │   └── ScannedDocument.swift          # 文档/证件模型、4 种滤镜、6 种证件物理尺寸模板与水印配置
    ├── Services/
    │   ├── TextRecognizer.swift           # Vision OCR 服务（方向标准化、倾角计算、逐字 boundingBox 采集）
    │   ├── ImageTextEditor.swift          # 双引擎协议 + LocalImageTextEditor（双线性背景+噪点+局部差异替换+艺术字）+ AIImageTextEditor
    │   ├── AIServiceClient.swift          # /models 实时拉取、/chat/completions 文本接口、豆包 SeedEdit / OpenAI images/edits
    │   ├── AuthService.swift              # AuthManager：Supabase 云端 Google 一键登录 + 邮箱/手机登录 + 云端完整注销
    │   ├── AgentPolicyStore.swift         # 轻量编排策略远程热更新（白名单校验、灰度、公开接口降级与本地缓存）
    │   ├── EvalSampleService.swift        # 受邀脱敏样本贡献、会话历史上传、撤回、贡献申请与管理员控制台 RPC
    │   ├── HistoryStore.swift             # 本地最近识字/修图作品历史持久化（最多 24 条）
    │   ├── DocumentImageProcessor.swift   # 边缘检测、透视矫正、滤镜、证件 A4 1:1 拼版、水印与多页 PDF
    │   ├── DocumentVaultStore.swift       # 我的文档本机库、后台 OCR 索引与可选 Supabase 手动备份
    │   ├── BiometricLockManager.swift     # Face ID / Touch ID / 锁屏密码证件隐私锁
    │   ├── OfflineNeuralEngine.swift      # V0.8.5 端侧 CoreML LaMa 按需下载/SHA-256 校验/子集字体与智能分流
    │   └── KeychainStore.swift            # iOS Keychain 加密读写工具
    ├── Views/
    │   ├── ImagePicker.swift              # 系统相机 / 相册选择器封装
    │   ├── ImageCropView.swift            # 手动自由拖拽裁剪与 90° 旋转组件（改字 + 翻译共用）
    │   ├── PhotoTranslationView.swift     # 14 语种 Apple 原生离线翻译 + AI 翻译 + AI 无痕译图
    │   ├── ImageTextEditView.swift        # 图片交互层（计算 scaledToFit 区域并叠加可点击文字框）
    │   ├── CompareSliderView.swift        # Before/After 滑动对比线、激光扫描、统一 AIProgressBarView 进度条与触感反馈
    │   ├── TextEditSheet.swift            # 上下分屏改字弹窗（本地实时预览 + 弹窗内直出 AI 精修）+ 全屏双指缩放查看器
    │   ├── AISettingsView.swift           # AI 服务商配置页（自动筛选已开通文本模型 + 5 大类全量模型单独查询）
    │   ├── APIKeyGuideView.swift          # 四平台统一教程（内置 4 个 720p MP4 视频 + 自选外部浏览器打开 + 分步图文）
    │   ├── InAppWebView.swift             # SFSafariViewController 封装
    │   ├── UserCenterView.swift           # 用户中心（VIP 徽章、个人资料详情、修改头像/昵称云端同步、贡献/管理员入口）
    │   ├── EvalContributionView.swift     # 脱敏案例贡献（原图/修改后双图同步涂抹 + 会话历史）、我的贡献与申请、管理员控制台
    │   ├── DocumentCameraPicker.swift     # VisionKit 文档相机、相册多选与系统分享面板封装
    │   ├── DocumentQuadCropView.swift     # 四角拖拽透视矫正与局部放大镜
    │   ├── DocumentCaptureFlowView.swift  # 文档/证件分面采集引导流程
    │   ├── DocumentDetailView.swift       # 文档/证件详情（A4 拼版、滤镜、水印、导出 PDF 与改字/翻译联动）
    │   ├── DocumentVaultView.swift        # 我的文档主列表（分类、OCR 搜索、隐私锁与云端备份管理）
    │   └── SplashScreenView.swift         # 3 秒全屏品牌开屏页（SplashHero + BrandLogo + 倒计时跳过）
    ├── Resources/                         # 4 个 720p H.264 离线教程 MP4（tutorial_doubao/wanx/deepseek/openai.mp4）
    └── Assets.xcassets/                   # AppIcon (1024x1024)、BrandLogo、SplashHero、AccentColor
```

---

## 4. 核心架构约定

- **坐标一致性**：所有图片在进入 OCR 和修图前，先经 `UIImage.normalizedUpImage()` 渲染为 `.up` 正向原图；Vision 返回的左下角归一化 `boundingBox` 通过 `RecognizedTextBlock.rect(in:)` 统一翻转到左上角坐标系。
- **双引擎修图扩展**：所有图片文字替换实现均遵循 `ImageTextEditorProtocol`，在 `ContentView.applyTextReplacement` 中按 `ImageEditEngineMode` 路由。
- **多模型能力路由**：
  - 文本能力（纠错/翻译/总结/排版）：DeepSeek、豆包、ChatGPT、自定义接口全部走 `AIServiceClient.runTextAction`（`/chat/completions`）。
  - 图像编辑能力：DeepSeek 仅支持文本。豆包 Seedream 走火山引擎 `/images/generations`，通义万相走 DashScope 异步任务与黑白蒙版，ChatGPT／自定义走 `/images/edits`（multipart 与透明孔洞蒙版）。

---

## 5. 分支管理、升版本、发版与装机流程

1. **开发分支规范（强制）**：
   - **禁止直接在 `main` 开发功能代码**；必须先从 `main` 切出独立版本分支（如 `git checkout -b V0.5.0`）进行需求文档更新、编码、提交推送与双端 CI 验证。
2. **发版前必做：同步升级双端版本号与 Release 更新日志**：
   - **iOS**：更新 `SnapOCR.xcodeproj/project.pbxproj` 中全部 `MARKETING_VERSION` 与 `CURRENT_PROJECT_VERSION`（当前 `v0.4.1` 为 `1.3.1` / `10`，下一版 `V0.5.0` 升至 `1.4.0` / `11`）。
   - **Android**：更新 `android/app/build.gradle.kts` 中的 `versionName` 与 `versionCode`（与 iOS 保持一致）。
   - **Release 说明**：在 `docs/releases/<标签>.md` 中更新双端共用发布说明，并在 `AGENTS.md` 与 `README.md` 同步记录。
3. **CI 校验 → 合并 `main` → 打 Tag 自动发布 GitHub Releases**：
   - 推送独立分支（`git push -u origin V0.5.0`）后，等待 GitHub Actions 中 **iOS Build & Release IPA** 与 **Android Build & Release APK** 两个工作流全部绿勾通过。
   - 确认全绿后合并回 `main`、打 `v*` 标签并推送，GitHub Actions 会自动编译并将 **`SnapOCR.ipa`** 与 **`SnapOCR-Android.apk`** 双端安装包同时挂载到 **GitHub Releases**：
     ```powershell
     git checkout main
     git merge V0.5.0 --no-edit
     git tag -a v0.5.0 -m "SnapOCR v0.5.0 (iOS + Android)"
     git push origin main V0.5.0 v0.5.0
     ```
4. **用户真机安装方式**：
   - 前往 `https://github.com/wangbxd/SnapOCR/releases` 下载对应版本 `Assets`：
     - **iPhone（Windows 免费装机）**：下载 `SnapOCR.ipa` → 用 **Sideloadly**（配合网页版 iTunes + iCloud）签入 iPhone → 手机信任开发者证书即可使用。
     - **Android**：直接下载 `SnapOCR-Android.apk` 安装即可。

---

## 6. 当前状态与迭代记录

- **已发布 `v0.1.0`**：完成拍照/相册离线 Vision OCR、双引擎原位改字初版、DeepSeek/豆包/ChatGPT 多模型接入与 GitHub Releases 自动发布 `.ipa`。
- **已发布 `v0.1.1`（详见 `docs/V0.1.1-plan.md`）**：
  1. 本地原位改字自然度升级（逐列像素双线性背景插值 + 噪点匹配 + 余弦柔边羽化 + 景深柔焦文字融合）。
  2. 集成 `1024×1024` 定制 AppIcon。
  3. 主页显式「AI 配置」按钮与改字弹窗直达入口。
- **已发布 `v0.1.2`（详见 `docs/V0.1.2-plan.md`）**：
  1. AI 设置页清晰化（内置服务商中文标签只读反显 + ChatGPT Plus/Pro 说明）。
  2. 原位改字上下分屏实时预览（支持一键对比原图）。
  3. 3 秒品牌开屏页（`SplashScreenView.swift` + `SplashHero`）。
- **已发布 `v0.1.3`（详见 `docs/V0.1.3-plan.md`）**：
  1. 实时拉取模型列表（`AIServiceClient.fetchAvailableModels`）。
  2. 专业修图细化（Vision 倾角识别 + 旋转、字体、字间距、描边、投影、局部放大预览）。
  3. 内置 API Key 图文+视频教程（`APIKeyGuideView.swift`）。
- **已发布 `v0.2.0`（详见 `docs/V0.2.0-plan.md`）**：
  1. 内嵌式动画+视频教程（`APIKeyGuideView` + `InAppWebView`）。
  2. 预览图点击全屏双指缩放查看器（1×~5×）。
  3. 不误改原图 + Vision 逐字 `boundingBox(for:)` 局部差异替换 + 8 种艺术字体与渐变/斜体/霓虹特效。
  4. 用户中心（`UserAccount.swift` / `AuthService.swift` / `UserCenterView.swift`）：手机/邮箱验证码登录注册、会员占位、退出与注销账号。
- **云端基础设施状态（Supabase Free + GitHub Actions）**：
  - **Supabase 项目**：`https://jpwkjvbznzcavqttpfot.supabase.co`（Project Ref：`jpwkjvbznzcavqttpfot`，Region：`us-east-1`，Pooler Host：`aws-2-us-east-1.pooler.supabase.com:5432`）。
  - **密钥格式注意**：本项目使用 Supabase 新版 `sb_publishable_...` 公开密钥；调用 Auth/REST 接口时只传 `apikey` 请求头，**不要**把 `sb_publishable_` 放进 `Authorization: Bearer`（已在 `AuthService.swift` 与 `supabase-keepalive.yml` 兼容）。
  - **GitHub Secrets（已全部配置并验证通过）**：`SUPABASE_URL`、`SUPABASE_ANON_KEY`、`SUPABASE_DB_URL`、`BACKUP_ENCRYPTION_PASSPHRASE`（所有真实密码与密钥严禁写入 Git 文件）。
  - **自动化运维（已验证绿勾）**：`Supabase Keep-Alive`（每 3 天 ping `/auth/v1/health` 与 `/auth/v1/settings` 防休眠）与 `Supabase Weekly DB Backup`（每周日 `pg_dump` + AES-256 加密，留存 90 天）。
  - **本地敏感配置存放**：本机所有密码/授权码等敏感信息统一保存在 gitignored 的 `.env.local`（严禁提交到公开仓库），新会话在本机可直接读取 `.env.local`。
  - **邮箱与短信状态（全部已按 6 位验证码配置完成）**：
    - **邮箱验证（已 100% 可用）**：Supabase Custom SMTP 已绑定 `wangbxd@foxmail.com`（`smtp.qq.com:465`），Email Auth `ENABLED`，OTP 长度 = **6 位**，中文验证码模板 `SnapOCR 拍照识字验证码`（`{{ .Token }}`）已生效。
    - **手机短信验证**：旧云端用阿里云普通短信服务，曾卡在国内短信签名报备。V0.5.1 的新版 Hook 改用阿里云号码认证服务（PNVS），部署与真码验收按[接入手册](docs/supabase-aliyun-setup.md#二阿里云号码认证服务对接)进行。
  - **已发布 `v0.2.1`（详见 `docs/V0.2.1-plan.md`）**：App 默认启用 Supabase 云端认证并预置公开 URL/Publishable Key，开箱即用 6 位真实邮箱验证码登录。
  - **已发布 `v0.3.0`（详见 `docs/V0.3.0-android-plan.md`）**：同步推出 Android 版（`android/`，`SnapOCR-Android.apk`），重构首页为底部 3 Tab 分类工作台，修复开屏底栏并隐藏开发者后端设置。
  - **已发布 `v0.3.1`（详见 `docs/V0.3.1-plan.md`）**：登录与注册彻底拆分（登录走账号+密码 `/auth/v1/token?grant_type=password`，注册/重置走 6 位验证码 + `PUT /auth/v1/user` 设密），并同步换装全新趣味 3D AppIcon（iOS `SnapOCR.ipa` + Android `SnapOCR-Android.apk` 均已双端发版）。
  - **已发布 `v0.4.0`（详见 `docs/V0.4.0-plan.md`）**：独立分支 `V0.4.0` 双端 CI 绿勾后合并 `main` 发版——暗房沉浸式修图画布 + Before/After 滑动对比线（`CompareSliderView.swift`）+ OCR 科技激光扫描动效 + 触感反馈 + 登录/VIP 黑金卡视觉重塑 + 首页最近作品画廊（`HistoryStore.swift`）+ Android 端同步升级为 3 Tab 分类工作台。
  - **Google OAuth 云端登录状态（已 100% 打通可用）**：
    - **Google Cloud 项目**：`SnapOCR`（`snapocr-517312`），Web OAuth 客户端已创建，回调 URI 为 `https://jpwkjvbznzcavqttpfot.supabase.co/auth/v1/callback`，授权网域 `jpwkjvbznzcavqttpfot.supabase.co` 已保存。
    - **Supabase 配置**：`Auth → URL Configuration → Redirect URLs` 已添加 `snapocr://auth/callback`；`Auth → Providers → Google` 已开启并填入 Client ID / Client Secret（凭据已存档于本机 gitignored 的 `.env.local`）。
    - **测试用户**：`wangboxin288@gmail.com` 已加入 Google 测试用户白名单（`1/100`），可直接在 iOS / Android 真机一键登录。
  - **已发布 `v0.4.1`（详见 `docs/V0.4.1-plan.md`）**：独立分支 `V0.4.1` 双端 CI 绿勾后合并 `main` 发版——双端新增 Google 一键登录（Supabase OAuth + `snapocr://auth/callback` 零依赖原生实现，兼容免费 Sideloadly 装机），隐藏未开通的国内手机号接码入口，保留邮箱 6 位验证码注册与密码登录。
  - **`v0.5.0`（`1.4.0` / `11`）**：双端实现局部重绘、OCR 回读与重试、人工预览核对、离线样式匹配、设备反馈统计及账号偏好同步。Android 先行发布，iOS 通过 `macos-latest` 构建原标签后已补至同一 Release。

---

- **`v0.5.1`（`1.4.1` / `12`）**：发布范围为账号级修图偏好同步、国内手机号短信认证和 IPA 版本字段修复。已应用正式数据库迁移并确认真实短信收码。详见[双端发布说明](docs/releases/v0.5.1.md)。
- **`v0.5.2`（`1.4.2` / `13`）**：修复 iPhone 冷启动首次拍照误开相册的问题；双端上线离线全图翻译与可选云端 AI 翻译。详见[双端发布说明](docs/releases/v0.5.2.md)。
- **`v0.5.3`（`1.4.3` / `14`）**：iOS 最低版本升至 18.0 并切换苹果原生 `Translation` 瘦身（IPA 从 ~17.8 MiB 降至 ~5.5 MiB）；修复豆包 `sequential_image_generation` HTTP 400 与报错后画布卡死；重构「我的」页面（黑金卡置顶、独立偏好二级页、头像/昵称云端同步）；「最近作品画廊」接入 Supabase 云端同步（迁移 `202612110002_user_media_and_works.sql` 已部署）。详见[双端发布说明](docs/releases/v0.5.3.md)。
- **`v0.5.4`（`1.4.4` / `15`）**：新增手动自由裁剪与 90° 旋转（图片改字 + 全图翻译）；全图翻译与 OCR 升级为 14 语种自动检测；缩短超时并新增取消按钮；AI 配置页下拉框仅展示已开通文本模型并支持单模型查询。详见[双端发布说明](docs/releases/v0.5.4.md)。
- **`v0.5.5`（`1.4.5` / `16`）**：原位改字弹窗底部直接发起并展示 AI 精修（不再跳回画布）、OCR 回读有差异时不丢图；全图翻译去黑条并新增「AI 无痕译图」、修复离线翻译锁定与重复确认弹窗；通义万相自动匹配地址并支持全量 5 大类模型分类查询；四平台统一教程内置 4 个 720p MP4 视频并支持自选外部浏览器；全 App 所有 AI 请求统一接入实时线性进度条。详见[双端发布说明](docs/releases/v0.5.5.md)。
- **`v0.5.6`（`1.4.6` / `17`）**：全图翻译移除「柔和覆盖」、修顶部按钮折行并新增内联 AI 服务商与模型选择；AI 配置页改为按需排查、默认过滤旧日期快照并支持关键词搜索与 6 大类全模型校验；适配阿里云百炼 `qwen-image-*` 多模态修图接口；修复 iPhone 广色域/HDR 与裁剪图合成失败；全 App 增加键盘确认按钮并修复按钮图标。详见[双端发布说明](docs/releases/v0.5.6.md)。

- **`v0.5.7`（`1.4.7` / `18`）**：修复删字后留空及 iOS 输入遮挡，新增跨模式图片历史、精修建议、页内模型选择、分段译图和对照保存。文字提取移入图片改字，iOS 画廊改为用户手动选择同步。详见[双端发布说明](docs/releases/v0.5.7.md)。
- **`v0.5.8`（`1.4.8` / `19`）**：修复百炼 `wan2.7-image` / `qwen-image-3.0-pro` 异步任务与欠费/余额提示，AI 中心模块化与 DeepSeek 自动余额展示，修图选单仅列近期模型，整图推荐提示词单选/删除，「我的」精简顶部金黄 `VIP` 徽章与原地展开「心情与音乐」下拉面板（联动本机音乐 App + 本地试听播放），首页画廊移至底部可折叠并支持长按上传/云端删除，开屏跳过按钮下移放大并换装全新水晶三棱镜 AppIcon。详见[双端发布说明](docs/releases/v0.5.8.md)。
- **`v0.6.0`（`1.5.0` / `20`）**：正式上线轻量编排 Agent 数据闭环——受邀脱敏样本贡献（原图/修改后双图同步涂抹遮挡、自助申请与一键撤回）、手机端管理员控制台（审批申请 / 查看 Agent 升级详细日志与候选策略 JSON / 一键转正或回滚）、`tools/eval_agent/` 后台评测与定时自动巡检调优、双端 `AgentPolicyStore` 远程策略热更新、完整云端注销、个人资料详情页与全输入框显式确认按钮。详见[双端发布说明](docs/releases/v0.6.0.md)。
- **`v0.6.1`（`1.5.1` / `21`）**：贡献脱敏案例支持附带「本次多轮修改会话历史」（纯文字指令/模型/OCR 提醒，撤回同步清空）；后台自动巡检升级为优先调用阿里云百炼 `qwen-vl-max` 进行脱敏局部双图 + 会话历史图文联合复盘（异常时自动回退 DeepSeek 纯文本与规则引擎）。详见[双端发布说明](docs/releases/v0.6.1.md)。
- **`v0.7.0`（`1.6.0` / `22`）**：正式上线「我的文档与证件扫描」——双端激活工作台入口与「我的」文档中心，支持原生/纯离线文档采集与四角透视矫正、4 种非破坏性画质滤镜、多页编排与标准 A4 PDF 导出、6 种证件物理尺寸 1:1 A4 拼版、防盗用斜向平铺水印、本机生物识别/锁屏证件隐私锁、后台离线 OCR 全文检索、一键流转原位改字/全图翻译，以及可选手动云端备份（私有桶 `user-documents` + 表 `snapocr_user_documents` + 注销清理迁移 `202612130001_v070_user_documents.sql` 已部署）。详见[双端发布说明](docs/releases/v0.7.0.md)。

- **`v0.7.1`（`1.6.1` / `23`）** 新增双端图片编辑、多轮 AI 修图、修改画廊、受邀图片贡献和分场景策略调优。详见[发布说明](docs/releases/v0.7.1.md)。

- **`v0.7.2`（`1.6.2` / `24`）** 改字场景路由、分批调优、后台依赖修复和离线评测配对检查。[发布说明](docs/releases/v0.7.2.md)

- **v0.7.3（1.6.3 / 25）** 双 Agent 独立管理、学习中心与云端队列。[发布说明](docs/releases/v0.7.3.md)
- **v0.7.4（1.6.4 / 26）** 双 Agent 新旧策略配对实测、质量与防退化闸门、费用控制与学习中心管理员盲评。[发布说明](docs/releases/v0.7.4.md)
- **v0.7.5（1.6.5 / 27）** 多轮修改纠错归因、脱敏成功案例记忆库、相似案例安全检索与冲突回退、撤回/注销清理与 `cache_epoch` 失效及开关记忆对照。[发布说明](docs/releases/v0.7.5.md)
- **v0.7.6（1.6.6 / 28）** 双 Agent 混合增量学习、典型失败经验库、核心摘要、专项/全局复盘去重计数及防历史退化闸门。[发布说明](docs/releases/v0.7.6.md)
- **v0.7.7（1.6.7 / 29）** 管理员纳管后台 AI 模型与 Vault 密钥、`auto_tune.py` 贯通 V0.7.5/V0.7.6 线上主循环、同义词与结构化归因增强及 CI 提速。[发布说明](docs/releases/v0.7.7.md)
- **v0.7.8（1.6.8 / 30）** 手机端管理员可视化开关百炼生图对照实测、配置人民币单批/总预算上限及有效天数。[发布说明](docs/releases/v0.7.8.md)
- **v0.7.9（1.6.9 / 31）** 双端统一 AI 中心跳转、蒙版橡皮空选区保护、火山（豆包）局部编辑与分组模型选单、统一 AI 进度条、多轮 AI 对话历史、图片贡献保留初始原图与会话历史；拍照全图翻译页面重设计、云端作品文件夹分组与重名询问+缩略图预览、管理员贡献样本多条件查询、贡献月配额动态/分级管理及迁移 `202612140008_v079_cloud_folders_admin_samples_quota.sql`。[方案](docs/V0.7.9-plan.md) · [发布说明](docs/releases/v0.7.9.md)
- **v0.8.0（1.7.0 / 32）** 云端分组整组删除、本地作品分组管理与删除、首页画廊分组筛选与作品多轮修改历史持久化回看、OCR 行尾伪字清洗与散碎/装饰字开关、整图精修提示词追加与贡献入口、贡献自定义异常分类、样本详情滑动对比与全屏缩放、全图翻译有图态画布升级、文档/证件扫描本机画质校验及配额热修迁移 `202612150001_v080_fix_quota_update_where.sql`。[方案](docs/V0.8.0-plan.md) · [发布说明](docs/releases/v0.8.0.md)
- **v0.8.1（1.7.1 / 33）** Phase 1 本地改字与本地修图引擎升级：双端 `LocalRenderParams` 远程热更新协议与向后兼容白名单夹紧、本地消除笔 ROI Masked PatchMatch 纹理合成、本地原位改字低频光照梯度融合与高方差底纹 PatchMatch 擦除、后台 `auto_tune.py` `local`/`photo_local` 分轨调优 `local_params` 及 4 项新增单测，并入库 V0.8.2–V0.8.5 全量本地算法自动进化路线图。[方案](docs/V0.8.1-plan.md) · [发布说明](docs/releases/v0.8.1.md)
- **v0.8.2（1.7.2 / 34）** Agent 自动化升级底座加固与本地消除闭环打通：生产迁移 `202612160001_v082_photo_local_queue.sql` 注册 `photo_local` 学习槽位（11 场景全绿）；`auto_tune.py` 调优前注入核心摘要/成功经验/失败防护并附带记忆置信度标签；新增零成本 `local_offline_eval.py` 离线防退化闸门、`check_queue.py --health-report` 健康告警摘要与受控 `comparison.py` 自动衔接；修复 iOS `LocalImageTextEditor` 并发自动闭包编译问题。[方案](docs/V0.8.2-plan.md) · [发布说明](docs/releases/v0.8.2.md)
- **v0.8.3（1.7.3 / 35）** 本地 OCR 后处理、场景路由与离线全图翻译自动进化：生产迁移 `202612170001_v083_ocr_post_scene.sql` 注册 `ocr_post` 槽位（12 场景全绿）并透传可选 `ocr_params`；双端接入 `OCRPolicyParams` 驱动行尾伪字清洗、碎字过滤与场景词典，扩展 `LocalRenderParams` 驱动底纹 PatchMatch 门槛与自动字重分段，离线全图翻译接入 `translation.local_params`；后台 `auto_tune.py` 与 `local_offline_eval.py` 接入 `ocr_post` 调优与离线防误删闸门。[方案](docs/V0.8.3-plan.md) · [发布说明](docs/releases/v0.8.3.md)
- **v0.8.4（1.7.4 / 36）** 文档/证件扫描与本地克隆图章算法升级及自动进化：生产迁移 `202612180001_v084_doc_scan_scene.sql` 注册 `doc_scan` 槽位（13 场景全绿）并透传可选 `doc_params`；双端本地克隆图章升级为距离场余弦柔边 + 周边环带亮度匹配克隆；双端接入 `DocScanPolicyParams` 驱动切边置信度、增强/黑白滤镜与拉普拉斯画质校验阈值；后台 `auto_tune.py` 接入 `doc_scan` 调优与单测。[方案](docs/V0.8.4-plan.md) · [发布说明](docs/releases/v0.8.4.md)
- **v0.8.5（1.7.5 / 37）** 端侧轻量 LaMa 离线消除按需下载、策略智能分流与子集化字体管理（路线图收官）：双端新增零主包膨胀的 `OfflineNeuralEngine`（HTTPS 按需下载/取消/64 位 SHA-256 强制校验/清缓存/4 套 3500 字印刷体子集字库，iOS 原生 CoreML 512×512 ROI 推理 + Android 可选 ONNX 调度与无缝 PatchMatch 回退）；`photo_local.local_params` 与后台 `auto_tune.py` 接入 `neural_min_mask_area_ratio` / `neural_min_border_stddev` 智能分流阈值调优与 47 项单测全绿（无新增 DB 迁移）。[方案](docs/V0.8.5-plan.md) · [发布说明](docs/releases/v0.8.5.md)
- **v0.8.6（1.7.6 / 38）** 离线引擎托管工作流与双端可视化管理界面：新增 `.github/workflows/offline-assets-release.yml` 一键量化托管 LaMa-Dilated 与 `offline-assets-manifest.json` 至 `offline-assets-v1` Release；双端 `OfflineNeuralEngine` 接入远端清单拉取与 iOS 端侧 `MLModel.compileModel` 原生编译；双端「我的 → 离线引擎与字体包管理」上线开关、下载进度条、取消、SHA-256 校验、清缓存与 4 套 3500 字子集字库入口（无新增 DB 迁移）。[方案](docs/V0.8.6-plan.md) · [发布说明](docs/releases/v0.8.6.md)
- **v0.8.7（1.7.7 / 39）** 后台自动筛选调优样本、生成和校验云端固定测试集。生产迁移 `202612190001` 已应用，Android 安装包已发布，iOS IPA 待补。[方案](docs/V0.8.7-plan.md) · [发布说明](docs/releases/v0.8.7.md)

- **v0.8.8（1.7.8 / 40）** 消除笔整区建议、对话历史独立滚动页、可选脱敏操作选区。Android 与 iOS 正式标签构建均通过。[发布说明](docs/releases/v0.8.8.md)

## 7. 待处理事项与下一阶段交接（Pending / Next）

**V0.8.10 后台维护**　已失败首批本地消除笔草稿的百炼图文复盘，见 [版本方案](docs/V0.8.10-plan.md)。

**V0.8.9 后台维护**　百炼视觉模型自动发现及按档次和发布日期优先选用，详见 [版本方案](docs/V0.8.9-plan.md)。

**当前发布基线 `v0.8.8`（`1.7.8` / `40`）**　消除笔区域确认、AI 会话历史和脱敏操作选区。双端正式标签构建通过并发布安装包，待真机验收。[版本方案与 CI 记录](docs/V0.8.8-plan.md) · [发布说明](docs/releases/v0.8.8.md)

**上一发布基线 `v0.8.7`（`1.7.7` / `39`）**　新会话先读 [V0.8.7 交接与开工提示词](docs/V0.8.7-handoff.md)，从最新远端 `main` 核对本次需求。生产已迁移，Android 安装包已发布，iOS IPA 待补。本地参数灰度仍需真实引擎对照。[版本方案](docs/V0.8.7-plan.md) · [发布说明](docs/releases/v0.8.7.md)

**双 Agent 长期入口**　凡涉及文字或图片 Agent 的升级、排查、评测、贡献、策略发布与回滚，先读 [双 Agent 升级与维护手册](docs/AGENT-UPGRADE.md)。每次变更同步维护手册中的现状、验收证据、升级记录和下一步，再更新对应版本方案。[V0.7.3 方案与交接](docs/V0.7.3-plan.md) 实现独立策略版本管理、学习中心和可配置门槛。上一版见 [V0.7.2 方案与交接](docs/V0.7.2-plan.md)。

**文档扫描历史交接**　文档扫描入口与早期真机验收见 [V0.7.0 方案](docs/V0.7.0-plan.md) 与 [V0.7.0 交接指南](docs/V0.7.0-handoff.md)。

**上一发布基线 `v0.8.6`（`1.7.6` / `38`）**　双端安装包已发布，离线资源 Release 当前提供 Android ONNX 与清单。iOS Core ML 与字体资产仍待交付。[V0.8.6 方案](docs/V0.8.6-plan.md)

历史基线参考：`v0.6.1`（`1.5.1` / `21`）详见 [V0.6.0 方案](docs/V0.6.0-plan.md) 与 [V0.6.0/V0.6.1 交接](docs/V0.6.0-handoff.md)。

**后台风格核验维护**。V0.5.1 的初始 OpenCV 版本与升级验收见[方案的依赖维护要求](docs/V0.5.1-plan.md#依赖维护与升级)。后续维护先核对实际后台依赖文件和最近通过的评测报告。更新依赖时同步记录版本、固定样本验证结果和回退版本，让后续开发会话能复现评分基线。

1. **【持续维护】共享 Agent**　受邀贡献、定时调优、灰度和双端拉取已实现。V0.7.2 已实现分批处理、改字场景路由及离线配对检查，待真机和真实模型验证。历史个人偏好见 [V0.5.1 计划](docs/V0.5.1-plan.md) 与 [开发交接](docs/V0.5.1-handoff.md)。按字子集化字体下发与 VIP 次数包留作后续迭代。
2. **【待处理】iPhone 原生「通过 Apple 登录（Sign in with Apple / 刷 Face ID 直登）」**：
   - **现状与卡点**：`Sign in with Apple` 强制要求付费 **\$99/年 Apple Developer 正式开发者账号**签名权限（`com.apple.developer.applesignin`），当前 Windows + Sideloadly 免费个人 Apple ID 无法签入（强加会在真机报 `Error 1000`）。
   - **后续动作**：待购买正式 Apple Developer 账号并准备上架 App Store 时，在 Xcode 开启 `Sign in with Apple` Capability，并在 Supabase `Auth → Providers → Apple` 填入配置即可对接。
3. **【待处理】Google OAuth 从「测试模式」切换为「正式发布（全网开放）」**：
   - **现状**：目前 `wangboxin288@gmail.com` 已在白名单内可直接登录测试；Google「发布应用」按钮需先在 `Google Auth Platform → 品牌塑造` 页面补填「应用首页链接」与「隐私权政策链接」（例如填写 GitHub 仓库主页或自建静态页）。
   - **后续动作**：对外开放任意陌生人 Google 账号登录前，补填上述链接后点击「发布应用」即可，App 无需重新打包。
4. **【待真机验收】国内手机号 6 位短信验证**：
   - V0.5.1 已在正式项目验证 PNVS 真实收码，双端安装包开放手机号入口。注册、重置密码及密码登录待双端真机验收。
5. **【其他可选迭代】**：
   - 拍照/选图前的图片裁剪与旋转预处理
   - 精细到单个词/子串级别的 `boundingBox(for:)` 点选改字（无需整行替换）
   - 自定义字体选择与更多 AI 模型预设（如 Gemini / 通义千问等）
