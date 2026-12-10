# SnapOCR - iOS 拍照识图应用

一个基于 SwiftUI 与 Apple Vision 框架的轻量级 iOS 拍照文字识别（OCR）应用，支持离线识别中文（简/繁）与英文。

## 功能特性

- **拍照识图**：调用系统相机拍照并自动识别图中文字
- **相册选图**：从系统相册选择图片进行文字识别
- **离线高精度 OCR**：基于系统原生 `Vision` 框架（`VNRecognizeTextRequest`），无需联网、无第三方依赖
- **一键复制**：支持查看、编辑并一键复制识别结果

## 环境要求

- macOS + Xcode 15.0 及以上
- iOS 16.0 及以上（相机功能需在真机运行，模拟器可使用相册选图）

## 文档

- [V0.1 项目介绍与实施方案](docs/V0.1-plan.md)

## 运行方式

1. 使用 Xcode 打开 `SnapOCR.xcodeproj`
2. 在 Signing & Capabilities 中选择你的 Apple Developer Team
3. 连接 iPhone 真机或选择模拟器，点击 Run 运行
