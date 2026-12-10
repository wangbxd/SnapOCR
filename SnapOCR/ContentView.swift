import SwiftUI
import UIKit

enum WorkspaceMode: String, CaseIterable, Identifiable {
    case imageEdit = "图片改字"
    case textExtract = "文字提取"

    var id: String { rawValue }
}

enum HomeTab: Hashable {
    case hub
    case aiCenter
    case profile
}

struct ContentView: View {
    @StateObject private var aiStore = AIProviderStore.shared
    @StateObject private var authManager = AuthManager.shared

    @State private var selectedTab: HomeTab = .hub

    var body: some View {
        TabView(selection: $selectedTab) {
            HomeDashboardView(
                aiStore: aiStore,
                authManager: authManager,
                onSwitchTab: { selectedTab = $0 }
            )
            .tabItem {
                Label("工作台", systemImage: "square.grid.2x2.fill")
            }
            .tag(HomeTab.hub)

            AISettingsView(store: aiStore, embeddedInTab: true)
                .tabItem {
                    Label("AI 中心", systemImage: "sparkles")
                }
                .tag(HomeTab.aiCenter)

            UserCenterView(authManager: authManager, embeddedInTab: true)
                .tabItem {
                    Label("我的", systemImage: "person.crop.circle")
                }
                .tag(HomeTab.profile)
        }
    }
}

// MARK: - Home Dashboard (Categorized Tool Hub)

private struct HomeDashboardView: View {
    @ObservedObject var aiStore: AIProviderStore
    @ObservedObject var authManager: AuthManager
    let onSwitchTab: (HomeTab) -> Void

    @State private var showComingSoonAlert: Bool = false
    @State private var comingSoonTitle: String = ""

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    headerBanner
                    heroCard

                    sectionHeader(title: "视觉与图像工具", subtitle: "离线高精度 · 支持 AI 无痕精修")
                    LazyVGrid(columns: columns, spacing: 14) {
                        NavigationLink {
                            OCRWorkspaceView(initialMode: .imageEdit, aiStore: aiStore)
                        } label: {
                            toolCard(
                                title: "图片原位改字",
                                subtitle: "点选图中文字替换\n艺术字与自然融合",
                                icon: "wand.and.stars",
                                gradient: [Color(red: 0.42, green: 0.30, blue: 0.95), Color(red: 0.62, green: 0.38, blue: 0.98)],
                                badge: "热门"
                            )
                        }
                        .buttonStyle(.plain)

                        NavigationLink {
                            OCRWorkspaceView(initialMode: .textExtract, aiStore: aiStore)
                        } label: {
                            toolCard(
                                title: "拍照提取文字",
                                subtitle: "中英高精度 OCR\nAI 纠错、翻译、总结",
                                icon: "doc.text.viewfinder",
                                gradient: [Color(red: 0.08, green: 0.48, blue: 0.96), Color(red: 0.14, green: 0.72, blue: 0.95)],
                                badge: "离线"
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    sectionHeader(title: "AI 与效率扩展", subtitle: "持续迭代更多智能场景")
                    LazyVGrid(columns: columns, spacing: 14) {
                        Button {
                            onSwitchTab(.aiCenter)
                        } label: {
                            toolCard(
                                title: "多模型 AI 配置",
                                subtitle: "DeepSeek / 豆包 / GPT\n内置图文视频教程",
                                icon: "sparkles",
                                gradient: [Color(red: 0.05, green: 0.65, blue: 0.60), Color(red: 0.15, green: 0.78, blue: 0.68)],
                                badge: aiStore.apiKey(for: aiStore.selectedProvider).isEmpty ? "待配置" : "已就绪"
                            )
                        }
                        .buttonStyle(.plain)

                        Button {
                            comingSoonTitle = "批量文档扫描与证件整理"
                            showComingSoonAlert = true
                        } label: {
                            toolCard(
                                title: "文档与证件扫描",
                                subtitle: "自动切边矫正\n多页 PDF 导出",
                                icon: "doc.viewfinder",
                                gradient: [Color(red: 0.95, green: 0.52, blue: 0.16), Color(red: 0.98, green: 0.68, blue: 0.24)],
                                badge: "即将上线"
                            )
                        }
                        .buttonStyle(.plain)

                        Button {
                            comingSoonTitle = "图片智能翻译（原位覆盖）"
                            showComingSoonAlert = true
                        } label: {
                            toolCard(
                                title: "拍照全图翻译",
                                subtitle: "外文菜单、路牌\n原位中英互译",
                                icon: "character.bubble.fill",
                                gradient: [Color(red: 0.88, green: 0.25, blue: 0.45), Color(red: 0.96, green: 0.42, blue: 0.55)],
                                badge: "规划中"
                            )
                        }
                        .buttonStyle(.plain)

                        Button {
                            onSwitchTab(.profile)
                        } label: {
                            toolCard(
                                title: "账号与云端权益",
                                subtitle: authManager.isLoggedIn ? "已登录：\(authManager.currentUser?.nickname ?? "")" : "6 位验证码登录\n多端账号互通",
                                icon: "person.crop.circle.badge.checkmark",
                                gradient: [Color(red: 0.24, green: 0.30, blue: 0.42), Color(red: 0.36, green: 0.44, blue: 0.58)],
                                badge: authManager.isLoggedIn ? "已登录" : "未登录"
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Color(.systemGroupedBackground))
            .navigationBarTitleDisplayMode(.inline)
            .alert(comingSoonTitle, isPresented: $showComingSoonAlert) {
                Button("知道了", role: .cancel) {}
            } message: {
                Text("该功能模块已纳入后续版本规划，敬请期待更新！")
            }
        }
    }

    private var headerBanner: some View {
        HStack(alignment: .center) {
            HStack(spacing: 10) {
                Image("BrandLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 36, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .shadow(color: Color.black.opacity(0.10), radius: 4, x: 0, y: 2)

                VStack(alignment: .leading, spacing: 2) {
                    Text("SnapOCR")
                        .font(.title3)
                        .fontWeight(.bold)
                    Text("AI 视觉与智能工具箱")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button {
                onSwitchTab(.profile)
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(authManager.isLoggedIn ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(authManager.currentUser?.nickname ?? "登录账号")
                        .font(.caption)
                        .fontWeight(.medium)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color(.secondarySystemGroupedBackground), in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    private var heroCard: some View {
        NavigationLink {
            OCRWorkspaceView(initialMode: .imageEdit, aiStore: aiStore)
        } label: {
            ZStack(alignment: .bottomTrailing) {
                LinearGradient(
                    colors: [
                        Color(red: 0.08, green: 0.16, blue: 0.36),
                        Color(red: 0.14, green: 0.36, blue: 0.78),
                        Color(red: 0.16, green: 0.58, blue: 0.88)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                Image(systemName: "viewfinder.circle.fill")
                    .font(.system(size: 110))
                    .foregroundStyle(Color.white.opacity(0.10))
                    .offset(x: 18, y: 22)

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("核心工作台")
                            .font(.caption2)
                            .fontWeight(.semibold)
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.22), in: Capsule())
                        Spacer()
                        Image(systemName: "arrow.right.circle.fill")
                            .font(.title3)
                            .foregroundStyle(Color.white.opacity(0.9))
                    }

                    Text("一拍即识，原位无痕改字")
                        .font(.title3)
                        .fontWeight(.bold)
                        .foregroundStyle(Color.white)

                    Text("离线中英文识别 · 双线性自然融合 · 8 种艺术字体 · 云端 AI 精修")
                        .font(.caption)
                        .foregroundStyle(Color.white.opacity(0.85))
                }
                .padding(18)
            }
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .shadow(color: Color.blue.opacity(0.18), radius: 10, x: 0, y: 5)
        }
        .buttonStyle(.plain)
    }

    private func sectionHeader(title: String, subtitle: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.headline)
            Spacer()
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 2)
    }

    private func toolCard(
        title: String,
        subtitle: String,
        icon: String,
        gradient: [Color],
        badge: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(Color.white)
                    .frame(width: 40, height: 40)
                    .background(
                        LinearGradient(colors: gradient, startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                    )
                Spacer()
                Text(badge)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(gradient.first ?? Color.blue)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background((gradient.first ?? Color.blue).opacity(0.12), in: Capsule())
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 132, alignment: .topLeading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

// MARK: - Dedicated OCR & In-Place Image Text Editing Studio

struct OCRWorkspaceView: View {
    @ObservedObject var aiStore: AIProviderStore

    @State private var workspaceMode: WorkspaceMode
    @State private var pickedRawImage: UIImage?
    @State private var originalImage: UIImage?
    @State private var currentImage: UIImage?
    @State private var editHistory: [UIImage] = []
    @State private var textBlocks: [RecognizedTextBlock] = []
    @State private var recognizedText: String = ""

    @State private var showTextOverlays: Bool = true
    @State private var editingBlock: RecognizedTextBlock?
    @State private var isProcessing: Bool = false
    @State private var processingHint: String = "正在识别文字..."

    @State private var showImagePicker: Bool = false
    @State private var pickerSourceType: UIImagePickerController.SourceType = .photoLibrary
    @State private var showAISettings: Bool = false
    @State private var errorMessage: String?
    @State private var toastMessage: String?

    init(initialMode: WorkspaceMode, aiStore: AIProviderStore) {
        self.aiStore = aiStore
        _workspaceMode = State(initialValue: initialMode)
    }

    var body: some View {
        VStack(spacing: 12) {
            Picker("模式", selection: $workspaceMode) {
                ForEach(WorkspaceMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            actionButtonsSection

            if workspaceMode == .imageEdit {
                imageEditSection
            } else {
                textExtractSection
            }
        }
        .padding()
        .navigationTitle(workspaceMode == .imageEdit ? "图片原位改字" : "拍照提取文字")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showAISettings = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                        Text("AI 配置")
                            .font(.subheadline)
                        Circle()
                            .fill(aiStore.apiKey(for: aiStore.selectedProvider).isEmpty ? Color.orange : Color.green)
                            .frame(width: 7, height: 7)
                    }
                }
            }
        }
        .sheet(isPresented: $showImagePicker) {
            ImagePicker(sourceType: pickerSourceType, selectedImage: $pickedRawImage)
                .ignoresSafeArea()
        }
        .sheet(isPresented: $showAISettings) {
            AISettingsView(store: aiStore)
        }
        .sheet(item: $editingBlock) { block in
            if let activeImg = currentImage {
                TextEditSheet(
                    sourceImage: activeImg,
                    block: block,
                    aiStore: aiStore
                ) { newText, style, engineMode in
                    applyTextReplacement(block: block, newText: newText, style: style, engineMode: engineMode)
                }
            }
        }
        .onChange(of: pickedRawImage) { newImage in
            guard let image = newImage else { return }
            runOCR(on: image)
        }
        .alert("提示", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("确定", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .overlay(alignment: .bottom) {
            if let toast = toastMessage {
                Text(toast)
                    .font(.subheadline)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 24)
                    .transition(.opacity)
            }
        }
    }

    private var actionButtonsSection: some View {
        HStack(spacing: 12) {
            Button {
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    pickerSourceType = .camera
                    showImagePicker = true
                } else {
                    errorMessage = "当前设备不支持相机（模拟器请使用“从相册选择”）。"
                }
            } label: {
                Label("拍照识别", systemImage: "camera")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)

            Button {
                pickerSourceType = .photoLibrary
                showImagePicker = true
            } label: {
                Label("从相册选择", systemImage: "photo.on.rectangle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
        }
    }

    private var imageEditSection: some View {
        VStack(spacing: 10) {
            ZStack {
                if let image = currentImage {
                    ImageTextEditView(
                        image: image,
                        blocks: textBlocks,
                        showOverlays: showTextOverlays
                    ) { tappedBlock in
                        editingBlock = tappedBlock
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color(.secondarySystemBackground))
                    )
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "wand.and.stars")
                            .font(.system(size: 46))
                            .foregroundStyle(.secondary)
                        Text("拍照或选图后，点击图中任意文字即可原位改字")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }

                if isProcessing {
                    VStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.large)
                        Text(processingHint)
                            .font(.subheadline)
                    }
                    .padding(20)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if currentImage != nil {
                HStack(spacing: 8) {
                    Image(systemName: "hand.tap")
                        .foregroundStyle(.secondary)
                    Text(textBlocks.isEmpty ? "未检测到可编辑文字" : "共识别 \(textBlocks.count) 处文字，点选框即可修改")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Toggle("文字框", isOn: $showTextOverlays)
                        .labelsHidden()
                        .scaleEffect(0.85)
                    Text("框显")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 10) {
                    Button {
                        undoLastEdit()
                    } label: {
                        Label("撤销", systemImage: "arrow.uturn.backward")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(editHistory.isEmpty)

                    Button {
                        restoreOriginalImage()
                    } label: {
                        Label("还原", systemImage: "arrow.counterclockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(editHistory.isEmpty)

                    Button {
                        resetAll()
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.bordered)

                    Button {
                        saveCurrentImageToPhotos()
                    } label: {
                        Label("保存相册", systemImage: "square.and.arrow.down")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .font(.subheadline)
            }
        }
    }

    private var textExtractSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("识别结果")
                    .font(.headline)
                Spacer()
                if !recognizedText.isEmpty {
                    ShareLink(item: recognizedText) {
                        Label("分享", systemImage: "square.and.arrow.up")
                            .font(.subheadline)
                    }
                    Button {
                        UIPasteboard.general.string = recognizedText
                        showToast("已复制到剪贴板")
                    } label: {
                        Label("复制", systemImage: "doc.on.doc")
                            .font(.subheadline)
                    }
                    .padding(.leading, 8)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Text("AI（\(aiStore.selectedProvider.displayName)）")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    ForEach(AITextAction.allCases) { action in
                        Button {
                            runAITextAction(action)
                        } label: {
                            Label(action.rawValue, systemImage: action.systemIcon)
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isProcessing || recognizedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }

            if isProcessing {
                VStack(spacing: 8) {
                    ProgressView()
                    Text(processingHint)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                TextEditor(text: $recognizedText)
                    .padding(8)
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(Color(.separator), lineWidth: 0.5)
                    )
            }
        }
    }

    private func runOCR(on image: UIImage) {
        isProcessing = true
        processingHint = "正在识别文字与位置..."
        textBlocks = []
        recognizedText = ""
        editHistory = []

        Task {
            do {
                let result = try await TextRecognizer.recognize(from: image)
                await MainActor.run {
                    originalImage = result.normalizedImage
                    currentImage = result.normalizedImage
                    textBlocks = result.blocks
                    recognizedText = result.fullText
                    isProcessing = false
                }
            } catch {
                await MainActor.run {
                    let upright = image.normalizedUpImage()
                    originalImage = upright
                    currentImage = upright
                    errorMessage = error.localizedDescription
                    isProcessing = false
                }
            }
        }
    }

    private func applyTextReplacement(
        block: RecognizedTextBlock,
        newText: String,
        style: TextReplacementStyle,
        engineMode: ImageEditEngineMode
    ) {
        guard let baseImage = currentImage else { return }
        isProcessing = true
        processingHint = engineMode == .local ? "正在本地原位修图..." : "正在调用 AI 无痕精修..."

        let editor: ImageTextEditorProtocol = (engineMode == .local)
            ? LocalImageTextEditor()
            : AIImageTextEditor(store: aiStore)

        Task {
            do {
                let edited = try await editor.replaceText(
                    in: baseImage,
                    target: block,
                    newText: newText,
                    style: style
                )
                await MainActor.run {
                    editHistory.append(baseImage)
                    currentImage = edited
                    if let idx = textBlocks.firstIndex(where: { $0.id == block.id }) {
                        textBlocks[idx].currentText = newText
                        recognizedText = textBlocks.map(\.currentText).joined(separator: "\n")
                    }
                    isProcessing = false
                    showToast("已替换为「\(newText)」")
                }
            } catch {
                await MainActor.run {
                    isProcessing = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func runAITextAction(_ action: AITextAction) {
        let sourceText = recognizedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sourceText.isEmpty else { return }

        let config = aiStore.activeConfig
        let apiKey = aiStore.apiKey(for: config.provider)

        isProcessing = true
        processingHint = "正在使用 \(config.provider.displayName) \(action.rawValue)..."

        Task {
            do {
                let output = try await AIServiceClient.runTextAction(
                    action: action,
                    text: sourceText,
                    config: config,
                    apiKey: apiKey
                )
                await MainActor.run {
                    recognizedText = output
                    isProcessing = false
                    showToast("已完成\(action.rawValue)")
                }
            } catch {
                await MainActor.run {
                    isProcessing = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func undoLastEdit() {
        guard let previous = editHistory.popLast() else { return }
        currentImage = previous
        showToast("已撤销上一步修图")
    }

    private func restoreOriginalImage() {
        guard let original = originalImage else { return }
        currentImage = original
        editHistory.removeAll()
        for idx in textBlocks.indices {
            textBlocks[idx].currentText = textBlocks[idx].originalText
        }
        recognizedText = textBlocks.map(\.currentText).joined(separator: "\n")
        showToast("已还原为原图")
    }

    private func saveCurrentImageToPhotos() {
        guard let image = currentImage else { return }
        PhotoLibrarySaver.save(image) { result in
            DispatchQueue.main.async {
                switch result {
                case .success:
                    showToast("已保存到系统相册")
                case .failure(let error):
                    errorMessage = "保存失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func resetAll() {
        pickedRawImage = nil
        originalImage = nil
        currentImage = nil
        editHistory = []
        textBlocks = []
        recognizedText = ""
    }

    private func showToast(_ text: String) {
        withAnimation {
            toastMessage = text
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            withAnimation {
                if toastMessage == text {
                    toastMessage = nil
                }
            }
        }
    }
}

// MARK: - Photo Library Saver Helper

private final class PhotoLibrarySaver: NSObject {
    private static var activeSavers: [PhotoLibrarySaver] = []
    private let completion: (Result<Void, Error>) -> Void

    private init(completion: @escaping (Result<Void, Error>) -> Void) {
        self.completion = completion
    }

    static func save(_ image: UIImage, completion: @escaping (Result<Void, Error>) -> Void) {
        let saver = PhotoLibrarySaver(completion: completion)
        activeSavers.append(saver)
        UIImageWriteToSavedPhotosAlbum(
            image,
            saver,
            #selector(saveCompleted(_:didFinishSavingWithError:contextInfo:)),
            nil
        )
    }

    @objc private func saveCompleted(
        _ image: UIImage,
        didFinishSavingWithError error: Error?,
        contextInfo: UnsafeRawPointer?
    ) {
        if let error = error {
            completion(.failure(error))
        } else {
            completion(.success(()))
        }
        Self.activeSavers.removeAll { $0 === self }
    }
}

#Preview {
    ContentView()
}
