import SwiftUI
import UIKit

/// 文档与证件详情页：多页预览 / 证件 A4 1:1 拼版、滤镜、防盗用水印、排序补页、导出 PDF / 存相册 / 分享、
/// OCR 提取与身份证号复制、联动「图片原位改字」/「拍照全图翻译」及手动云端备份。
struct DocumentDetailView: View {
    let documentID: UUID

    @ObservedObject private var store = DocumentVaultStore.shared
    @ObservedObject private var authManager = AuthManager.shared
    @ObservedObject private var aiStore = AIProviderStore.shared
    @ObservedObject private var historyStore = HistoryStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var selectedPageIndex = 0
    @State private var showIDSheetPreview = true
    @State private var previewImage: UIImage?
    @State private var isRendering = false

    @State private var showRenameAlert = false
    @State private var renameText = ""
    @State private var showWatermarkSheet = false
    @State private var showPageManager = false
    @State private var showOCRSheet = false
    @State private var showAddCamera = false
    @State private var showAddLibrary = false
    @State private var cropQueue: [UIImage] = []
    @State private var showCrop = false

    @State private var shareItems: [Any] = []
    @State private var showShareSheet = false
    @State private var isExporting = false
    @State private var toastMessage: String?

    @State private var showUnwatermarkedUploadAlert = false
    @State private var showDeleteCloudAlert = false
    @State private var showDeleteLocalAlert = false

    @State private var forwardImageForEdit: UIImage?
    @State private var forwardImageForTranslate: UIImage?

    private var document: ScannedDocument? { store.document(id: documentID) }

    private var activePage: ScannedPage? {
        guard let document, !document.pages.isEmpty else { return nil }
        let safeIndex = min(max(selectedPageIndex, 0), document.pages.count - 1)
        return document.pages[safeIndex]
    }

    var body: some View {
        Group {
            if let document {
                content(for: document)
            } else {
                ContentUnavailableView("文档不存在或已删除", systemImage: "doc.questionmark")
            }
        }
        .navigationTitle(document?.title ?? "文档详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let document {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        exportAndSharePDF(document)
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .disabled(isExporting)

                    Menu {
                        Button {
                            renameText = document.title
                            showRenameAlert = true
                        } label: {
                            Label("重命名", systemImage: "pencil")
                        }
                        Button {
                            store.togglePin(document.id)
                        } label: {
                            Label(document.isPinned ? "取消置顶" : "置顶文档", systemImage: document.isPinned ? "pin.slash" : "pin")
                        }
                        Menu {
                            ForEach(DocumentCategory.allCases) { category in
                                Button {
                                    store.setCategory(document.id, to: category)
                                } label: {
                                    if document.category == category {
                                        Label(category.title, systemImage: "checkmark")
                                    } else {
                                        Text(category.title)
                                    }
                                }
                            }
                        } label: {
                            Label("更改分类", systemImage: "folder")
                        }
                        if document.template == nil {
                            Button {
                                showPageManager = true
                            } label: {
                                Label("页面排序与管理", systemImage: "rectangle.stack")
                            }
                        }
                        Divider()
                        if authManager.currentUser?.isCloudVerified == true {
                            if document.isSyncedToCloud {
                                Button(role: .destructive) {
                                    showDeleteCloudAlert = true
                                } label: {
                                    Label("删除云端副本（保留本机）", systemImage: "icloud.slash")
                                }
                            } else {
                                Button {
                                    triggerCloudUpload(document)
                                } label: {
                                    Label("手动备份到云端", systemImage: "icloud.and.arrow.up")
                                }
                            }
                        }
                        Button(role: .destructive) {
                            showDeleteLocalAlert = true
                        } label: {
                            Label("删除本机文档", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
        .alert("重命名文档", isPresented: $showRenameAlert) {
            TextField("文档名称", text: $renameText)
            Button("取消", role: .cancel) {}
            Button("确定") {
                store.rename(documentID, to: renameText)
            }
        }
        .alert("敏感证件云端备份提醒", isPresented: $showUnwatermarkedUploadAlert) {
            Button("先去添加水印") { showWatermarkSheet = true }
            Button("仍然上传备份", role: .destructive) {
                Task { await store.uploadToCloud(documentID) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("该文档属于证件分类且未开启防盗用水印。建议仅保留在本机沙盒，或先添加斜向水印后再备份至云端。")
        }
        .alert("删除云端副本？", isPresented: $showDeleteCloudAlert) {
            Button("删除云端副本", role: .destructive) {
                if let document, let pdf = document.cloudPDFPath, let cover = document.cloudCoverPath {
                    Task { await store.deleteCloudCopy(id: document.id, pdfPath: pdf, coverPath: cover) }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅移除云端存储的 PDF 与缩略图，本机扫描原件不受影响。")
        }
        .alert("删除本机文档？", isPresented: $showDeleteLocalAlert) {
            Button("删除", role: .destructive) {
                store.delete(documentID)
                dismiss()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除后本机扫描原件无法恢复。")
        }
        .sheet(isPresented: $showWatermarkSheet) {
            if let document {
                WatermarkEditorSheet(config: document.watermark) { updated in
                    store.setWatermark(updated, in: document.id)
                }
            }
        }
        .sheet(isPresented: $showPageManager) {
            if let document {
                DocumentPageManagerSheet(document: document) {
                    showPageManager = false
                }
            }
        }
        .sheet(isPresented: $showOCRSheet) {
            if let document {
                DocumentOCRTextSheet(document: document)
            }
        }
        .sheet(isPresented: $showShareSheet) {
            ActivityShareSheet(items: shareItems)
        }
        .fullScreenCover(isPresented: $showAddCamera) {
            DocumentCameraPicker(
                onFinish: { images in
                    showAddCamera = false
                    store.addPages(images, to: documentID)
                },
                onCancel: { showAddCamera = false }
            )
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showAddLibrary) {
            PhotoLibraryMultiPicker(selectionLimit: 0) { images in
                showAddLibrary = false
                guard !images.isEmpty else { return }
                cropQueue = images
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { showCrop = true }
            }
            .ignoresSafeArea()
        }
        .fullScreenCover(isPresented: $showCrop) {
            DocumentQuadCropView(
                images: cropQueue,
                title: "调整补页边缘",
                onComplete: { images in
                    showCrop = false
                    store.addPages(images, to: documentID)
                },
                onCancel: { showCrop = false }
            )
        }
        .navigationDestination(isPresented: Binding(
            get: { forwardImageForEdit != nil },
            set: { if !$0 { forwardImageForEdit = nil } }
        )) {
            OCRWorkspaceView(
                initialMode: .imageEdit,
                aiStore: aiStore,
                historyStore: historyStore,
                preloadImage: forwardImageForEdit
            )
        }
        .navigationDestination(isPresented: Binding(
            get: { forwardImageForTranslate != nil },
            set: { if !$0 { forwardImageForTranslate = nil } }
        )) {
            OCRWorkspaceView(
                initialMode: .imageTranslation,
                aiStore: aiStore,
                historyStore: historyStore,
                preloadImage: forwardImageForTranslate
            )
        }
    }

    // MARK: - Main Content

    @ViewBuilder
    private func content(for document: ScannedDocument) -> some View {
        VStack(spacing: 0) {
            if document.template != nil {
                Picker("预览模式", selection: $showIDSheetPreview) {
                    Text("A4 1:1 拼版").tag(true)
                    Text("单面原件").tag(false)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }

            ZStack {
                Color(.systemGroupedBackground)
                if let previewImage {
                    Image(uiImage: previewImage)
                        .resizable()
                        .scaledToFit()
                        .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
                        .padding(14)
                } else {
                    ProgressView("正在渲染...")
                }

                if isRendering || isExporting || store.isSyncingCloud {
                    ProgressView(isExporting ? "正在生成 PDF..." : (store.isSyncingCloud ? "云端处理中..." : "正在渲染..."))
                        .padding(14)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                }

                if let toast = toastMessage ?? store.cloudStatus {
                    VStack {
                        Spacer()
                        Text(toast)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color.black.opacity(0.75), in: Capsule())
                            .padding(.bottom, 12)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if document.pages.count > 1 && !(document.template != nil && showIDSheetPreview) {
                pageStrip(for: document)
            }

            controlsBar(for: document)
        }
        .task(id: renderKey(for: document)) {
            await refreshPreview(for: document)
        }
    }

    private func renderKey(for document: ScannedDocument) -> String {
        let safeIndex = min(max(selectedPageIndex, 0), max(document.pages.count - 1, 0))
        let page = document.pages.indices.contains(safeIndex) ? document.pages[safeIndex] : nil
        return "\(document.id)-\(document.updatedAt.timeIntervalSince1970)-\(safeIndex)-\(showIDSheetPreview)-\(page?.filterMode.rawValue ?? "")-\(page?.quarterTurns ?? 0)-\(document.watermark.enabled)-\(document.watermark.text)"
    }

    private func pageStrip(for document: ScannedDocument) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(document.pages.enumerated()), id: \.element.id) { item in
                    let isSelected = item.offset == min(selectedPageIndex, document.pages.count - 1)
                    Button {
                        selectedPageIndex = item.offset
                    } label: {
                        let label = document.template?.sideTitles.indices.contains(item.offset) == true
                            ? document.template!.sideTitles[item.offset]
                            : "第 \(item.offset + 1) 页"
                        Text(label)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(isSelected ? Color.orange : Color(.secondarySystemGroupedBackground), in: Capsule())
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
                if document.template == nil {
                    Menu {
                        if DocumentCameraPicker.isSupported {
                            Button { showAddCamera = true } label: { Label("相机继续扫描", systemImage: "camera.viewfinder") }
                        }
                        Button { showAddLibrary = true } label: { Label("从相册补页", systemImage: "photo.on.rectangle") }
                    } label: {
                        Label("补页", systemImage: "plus")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.indigo.opacity(0.14), in: Capsule())
                            .foregroundStyle(Color.indigo)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(Color(.secondarySystemGroupedBackground))
    }

    private func controlsBar(for document: ScannedDocument) -> some View {
        VStack(spacing: 10) {
            // 非破坏性画质滤镜切换
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(DocumentFilterMode.allCases) { mode in
                        let selected = activePage?.filterMode == mode
                        Button {
                            if let page = activePage {
                                if document.template != nil && showIDSheetPreview {
                                    store.applyFilterToAll(mode, in: document.id)
                                } else {
                                    store.setFilter(mode, pageID: page.id, in: document.id)
                                }
                            }
                        } label: {
                            Label(mode.title, systemImage: mode.icon)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(selected ? Color.orange.opacity(0.18) : Color(.tertiarySystemFill), in: Capsule())
                                .foregroundStyle(selected ? Color.orange : Color.primary)
                        }
                        .buttonStyle(.plain)
                    }
                    if document.pages.count > 1, let page = activePage {
                        Button("应用全部页") {
                            store.applyFilterToAll(page.filterMode, in: document.id)
                            showToast("已将「\(page.filterMode.title)」应用到全部 \(document.pages.count) 页")
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.indigo)
                        .padding(.horizontal, 8)
                    }
                }
                .padding(.horizontal, 14)
            }

            Divider()

            // 主操作栏：旋转、水印、OCR、导出/相册、改字/翻译联动
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 16) {
                    if let page = activePage {
                        actionButton(title: "旋转 90°", icon: "rotate.right") {
                            store.rotate(pageID: page.id, in: document.id)
                        }
                    }
                    actionButton(
                        title: document.watermark.enabled ? "水印已开" : "防盗水印",
                        icon: "shield.lefthalf.filled",
                        tint: document.watermark.enabled ? .orange : .primary
                    ) {
                        showWatermarkSheet = true
                    }
                    actionButton(title: "提取文字", icon: "doc.text.magnifyingglass") {
                        showOCRSheet = true
                    }
                    actionButton(title: "导出 PDF", icon: "doc.richtext", tint: .indigo) {
                        exportAndSharePDF(document)
                    }
                    actionButton(title: "存相册", icon: "square.and.arrow.down") {
                        Task {
                            let count = await store.saveToPhotoAlbum(document)
                            showToast("已保存 \(count) 张高清图到系统相册")
                        }
                    }
                    actionButton(title: "原位改字", icon: "wand.and.stars", tint: .purple) {
                        forwardCurrentPage(document, forTranslation: false)
                    }
                    actionButton(title: "全图翻译", icon: "character.bubble", tint: .pink) {
                        forwardCurrentPage(document, forTranslation: true)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .padding(.vertical, 10)
        .background(Color(.systemBackground))
    }

    private func actionButton(title: String, icon: String, tint: Color = .primary, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .medium))
                Text(title)
                    .font(.caption2)
            }
            .foregroundStyle(tint)
            .frame(minWidth: 52)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Actions

    private func refreshPreview(for document: ScannedDocument) async {
        isRendering = true
        let image: UIImage?
        if document.template != nil && showIDSheetPreview {
            image = await store.outputImage(for: document, index: 0)
        } else if let page = activePage {
            image = await store.renderedPage(page, in: document, includeWatermark: true)
        } else {
            image = nil
        }
        previewImage = image
        isRendering = false
    }

    private func exportAndSharePDF(_ document: ScannedDocument) {
        isExporting = true
        Task {
            do {
                let url = try await store.exportPDF(for: document)
                isExporting = false
                shareItems = [url]
                showShareSheet = true
            } catch {
                isExporting = false
                showToast("PDF 生成失败：\(error.localizedDescription)")
            }
        }
    }

    private func forwardCurrentPage(_ document: ScannedDocument, forTranslation: Bool) {
        Task {
            let image: UIImage?
            if let page = activePage {
                image = await store.renderedPage(page, in: document, includeWatermark: false)
            } else {
                image = nil
            }
            guard let image else {
                showToast("无法读取当前页面图像")
                return
            }
            if forTranslation {
                forwardImageForTranslate = image
            } else {
                forwardImageForEdit = image
            }
        }
    }

    private func triggerCloudUpload(_ document: ScannedDocument) {
        if document.isIDDocument && !document.watermark.enabled {
            showUnwatermarkedUploadAlert = true
        } else {
            Task { await store.uploadToCloud(document.id) }
        }
    }

    private func showToast(_ text: String) {
        toastMessage = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
            if toastMessage == text { toastMessage = nil }
        }
    }
}

// MARK: - Watermark Editor Sheet

private struct WatermarkEditorSheet: View {
    @State var config: WatermarkConfig
    let onSave: (WatermarkConfig) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var textFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("开启防盗用斜向水印", isOn: $config.enabled)
                    Toggle("自动附带当日日期", isOn: $config.appendDate)
                        .disabled(!config.enabled)
                } footer: {
                    Text("水印仅叠加在导出 PDF、相册保存与预览层，不会破坏本机原件底图。")
                }

                if config.enabled {
                    Section("水印文案") {
                        TextField("输入用途说明", text: $config.text)
                            .focused($textFocused)
                            .submitLabel(.done)
                        ForEach(WatermarkConfig.presets, id: \.self) { preset in
                            Button {
                                config.text = preset
                            } label: {
                                HStack {
                                    Text(preset)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    if config.text == preset {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(Color.orange)
                                    }
                                }
                            }
                        }
                    }

                    Section("样式微调") {
                        VStack(alignment: .leading) {
                            HStack {
                                Text("透明度")
                                Spacer()
                                Text("\(Int(config.opacity * 100))%")
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $config.opacity, in: 0.12...0.45, step: 0.01)
                        }
                        VStack(alignment: .leading) {
                            HStack {
                                Text("倾斜角度")
                                Spacer()
                                Text("\(Int(config.angleDegrees))°")
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $config.angleDegrees, in: -60...60, step: 5)
                        }
                        Picker("字号", selection: $config.size) {
                            ForEach(WatermarkSize.allCases) { size in
                                Text(size.title).tag(size)
                            }
                        }
                        .pickerStyle(.segmented)
                        Picker("颜色", selection: $config.color) {
                            ForEach(WatermarkColor.allCases) { color in
                                Text(color.title).tag(color)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    Section("预览文案") {
                        Text(config.renderedText())
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("防盗用安全水印")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") {
                        onSave(config)
                        dismiss()
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { textFocused = false }
                }
            }
        }
    }
}

// MARK: - Page Manager Sheet

private struct DocumentPageManagerSheet: View {
    let document: ScannedDocument
    let onClose: () -> Void
    @ObservedObject private var store = DocumentVaultStore.shared

    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(document.pages.enumerated()), id: \.element.id) { item in
                    HStack(spacing: 12) {
                        if let thumb = store.baseImage(for: item.element, in: document) {
                            Image(uiImage: thumb)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 48, height: 64)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text("第 \(item.offset + 1) 页")
                                .font(.subheadline.weight(.semibold))
                            Text(item.element.filterMode.title)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            store.rotate(pageID: item.element.id, in: document.id)
                        } label: {
                            Image(systemName: "rotate.right")
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .onMove { source, destination in
                    store.movePages(in: document.id, from: source, to: destination)
                }
                .onDelete { offsets in
                    store.deletePages(in: document.id, at: offsets)
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("页面排序与管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { onClose() }
                }
            }
        }
    }
}

// MARK: - OCR Text & ID Number Quick Copy Sheet

private struct DocumentOCRTextSheet: View {
    let document: ScannedDocument
    @Environment(\.dismiss) private var dismiss
    @State private var copiedHint: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !document.detectedIDNumbers.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("识别到的证件号码")
                                .font(.subheadline.weight(.semibold))
                            ForEach(document.detectedIDNumbers, id: \.self) { number in
                                HStack {
                                    Text(masked(number))
                                        .font(.system(.body, design: .monospaced))
                                    Spacer()
                                    Button("复制原号") {
                                        UIPasteboard.general.string = number
                                        copiedHint = "已复制完整证件号"
                                    }
                                    .buttonStyle(.bordered)
                                    .font(.caption)
                                }
                                .padding(10)
                                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("文档 OCR 全文")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            if !document.fullOCRText.isEmpty {
                                Button("复制全文") {
                                    UIPasteboard.general.string = document.fullOCRText
                                    copiedHint = "已复制全部文字"
                                }
                                .font(.caption.weight(.semibold))
                            }
                        }
                        if document.isOCRPending && document.fullOCRText.isEmpty {
                            ProgressView("正在后台离线识别文字...")
                                .padding(.vertical, 20)
                        } else if document.fullOCRText.isEmpty {
                            Text("未识别到可复制文字。")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        } else {
                            Text(document.fullOCRText)
                                .font(.body)
                                .textSelection(.enabled)
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                        }
                    }

                    if let copiedHint {
                        Text(copiedHint)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.green)
                    }
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("文字与证件信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func masked(_ idNumber: String) -> String {
        guard idNumber.count == 18 else { return idNumber }
        return "\(idNumber.prefix(6))********\(idNumber.suffix(4))"
    }
}
