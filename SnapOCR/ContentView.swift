import SwiftUI
import UIKit

enum WorkspaceMode: String, CaseIterable, Identifiable {
    case imageEdit = "图片改字"
    case textExtract = "文字提取"

    var id: String { rawValue }
}

struct ContentView: View {
    @StateObject private var aiStore = AIProviderStore.shared
    @StateObject private var authManager = AuthManager.shared

    @State private var workspaceMode: WorkspaceMode = .imageEdit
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
    @State private var showUserCenter: Bool = false
    @State private var errorMessage: String?
    @State private var toastMessage: String?

    var body: some View {
        NavigationStack {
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
            .navigationTitle("拍照识字")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showUserCenter = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: authManager.isLoggedIn ? "person.crop.circle.fill" : "person.crop.circle")
                            Text(authManager.currentUser?.nickname ?? "登录")
                                .font(.subheadline)
                                .lineLimit(1)
                            if authManager.isLoggedIn {
                                Circle()
                                    .fill(Color.green)
                                    .frame(width: 6, height: 6)
                            }
                        }
                    }
                }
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
            .sheet(isPresented: $showUserCenter) {
                UserCenterView(authManager: authManager)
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
    }

    // MARK: - Top Buttons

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

    // MARK: - Image Edit Mode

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

    // MARK: - Text Extract & AI Assistant Mode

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

            // AI Text Assistant Bar (DeepSeek / Doubao / ChatGPT)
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

    // MARK: - Actions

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
