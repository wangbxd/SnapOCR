import SwiftUI
import UIKit

enum DocumentCaptureMode: Identifiable, Equatable {
    case document
    case idCard(IDCardTemplate)

    var id: String {
        switch self {
        case .document: return "document"
        case .idCard(let template): return "id-\(template.rawValue)"
        }
    }

    var template: IDCardTemplate? {
        if case .idCard(let template) = self { return template }
        return nil
    }
}

/// 新建文档 / 证件的采集流程：相机自动切边或相册导入 → 四角矫正 → 证件分面引导 → 保存到我的文档。
struct DocumentCaptureFlowView: View {
    let mode: DocumentCaptureMode
    let onSaved: (UUID) -> Void
    let onCancel: () -> Void

    @ObservedObject private var store = DocumentVaultStore.shared

    @State private var collected: [UIImage] = []
    @State private var qualityWarnings: [Int: String] = [:]
    @State private var confirmSaveWithWarning = false
    @State private var showDocCamera = false
    @State private var showSystemCamera = false
    @State private var systemCameraImage: UIImage?
    @State private var showLibrary = false
    @State private var cropQueue: [UIImage] = []
    @State private var showCrop = false
    @State private var title = ""
    @State private var category: DocumentCategory = .contract
    @FocusState private var titleFocused: Bool

    private var template: IDCardTemplate? { mode.template }
    private var requiredSides: Int { template?.sideTitles.count ?? 0 }
    private var isReadyToSave: Bool {
        template == nil ? !collected.isEmpty : collected.count >= requiredSides
    }
    private var canCaptureMore: Bool { template == nil || collected.count < requiredSides }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    headerCard
                    if template != nil {
                        idStepsSection
                    } else {
                        documentPagesSection
                    }
                    if canCaptureMore {
                        captureButtons
                    }
                    if isReadyToSave {
                        saveSection
                    }
                    privacyNote
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(template.map { "扫描\($0.title)" } ?? "新建文档扫描")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { onCancel() }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { titleFocused = false }
                }
            }
        }
        .fullScreenCover(isPresented: $showDocCamera) {
            DocumentCameraPicker(
                onFinish: { images in
                    showDocCamera = false
                    append(images)
                },
                onCancel: { showDocCamera = false }
            )
            .ignoresSafeArea()
        }
        .fullScreenCover(isPresented: $showSystemCamera) {
            ImagePicker(sourceType: .camera, selectedImage: $systemCameraImage)
                .ignoresSafeArea()
        }
        .sheet(isPresented: $showLibrary) {
            PhotoLibraryMultiPicker(selectionLimit: template == nil ? 0 : 1) { images in
                showLibrary = false
                queueForCrop(images)
            }
            .ignoresSafeArea()
        }
        .fullScreenCover(isPresented: $showCrop) {
            DocumentQuadCropView(
                images: cropQueue,
                title: currentSideTitle.map { "调整\($0)边缘" } ?? "调整文档边缘",
                onComplete: { images in
                    showCrop = false
                    append(images)
                },
                onCancel: { showCrop = false }
            )
        }
        .onChange(of: systemCameraImage) { _, image in
            guard let image else { return }
            systemCameraImage = nil
            queueForCrop([image])
        }
        .alert("扫描清晰度提醒", isPresented: $confirmSaveWithWarning) {
            Button("仍要保存") { performSave() }
            Button("返回检查/重拍", role: .cancel) {}
        } message: {
            Text(qualityWarningSummary + "\n\n建议重新拍摄以确保打印和文字识别清晰，或选择仍要保存。")
        }
    }

    private var qualityWarningSummary: String {
        qualityWarnings.keys.sorted().compactMap { idx in
            guard let msg = qualityWarnings[idx] else { return nil }
            return "第 \(idx + 1) 页：\(msg)"
        }.joined(separator: "\n")
    }

    private var currentSideTitle: String? {
        guard let template, collected.count < template.sideTitles.count else { return nil }
        return template.sideTitles[collected.count]
    }

    // MARK: - Sections

    private var headerCard: some View {
        HStack(spacing: 14) {
            Image(systemName: template?.icon ?? "doc.viewfinder")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 56, height: 56)
                .background(
                    LinearGradient(colors: [Color(red: 0.95, green: 0.52, blue: 0.16), Color(red: 0.98, green: 0.68, blue: 0.24)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
            VStack(alignment: .leading, spacing: 4) {
                Text(template.map { "\($0.title) · A4 1:1 拼版" } ?? "多页文档扫描")
                    .font(.headline)
                Text(template == nil
                     ? "相机自动切边连拍，或从相册导入后手动拖动四角拉直。"
                     : "按引导依次采集各面，自动按真实尺寸排版到 A4，可直接打印。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var idStepsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let template {
                ForEach(Array(template.sideTitles.enumerated()), id: \.offset) { item in
                    let index = item.offset
                    HStack(spacing: 12) {
                        ZStack {
                            if index < collected.count {
                                Image(uiImage: collected[index])
                                    .resizable()
                                    .scaledToFill()
                            } else {
                                Color(.tertiarySystemFill)
                                Image(systemName: "camera.viewfinder")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(width: 96, height: 62)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                        VStack(alignment: .leading, spacing: 3) {
                            Text("第 \(index + 1)/\(template.sideTitles.count) 步：\(item.element)")
                                .font(.subheadline.weight(.semibold))
                            Text(index < collected.count ? "已采集" : (index == collected.count ? "等待采集" : "待前一步完成"))
                                .font(.caption)
                                .foregroundStyle(index < collected.count ? Color.green : Color.secondary)
                        }
                        Spacer()
                        if index == collected.count - 1 {
                            Button("重拍") { collected.removeLast() }
                                .font(.caption.weight(.medium))
                                .buttonStyle(.bordered)
                        }
                    }
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color(.secondarySystemGroupedBackground))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(index == collected.count ? Color.orange : Color.clear, lineWidth: 1.5)
                    )
                }
            }
        }
    }

    private var documentPagesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(collected.isEmpty ? "还没有页面" : "已采集 \(collected.count) 页")
                .font(.subheadline.weight(.semibold))
            if !collected.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(Array(collected.enumerated()), id: \.offset) { item in
                            ZStack(alignment: .topTrailing) {
                                Image(uiImage: item.element)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 84, height: 112)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                Button {
                                    collected.remove(at: item.offset)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 18))
                                        .foregroundStyle(.white, Color.black.opacity(0.6))
                                }
                                .padding(4)
                            }
                            .overlay(alignment: .bottomLeading) {
                                Text("\(item.offset + 1)")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.black.opacity(0.55), in: Capsule())
                                    .padding(4)
                            }
                        }
                    }
                }
            }
        }
    }

    private var captureButtons: some View {
        VStack(spacing: 10) {
            if let side = currentSideTitle {
                Text("请采集：\(side)")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button {
                if DocumentCameraPicker.isSupported {
                    showDocCamera = true
                } else {
                    showSystemCamera = true
                }
            } label: {
                Label(collected.isEmpty || template != nil ? "相机扫描（自动切边）" : "继续扫描补页", systemImage: "camera.viewfinder")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)

            HStack(spacing: 10) {
                Button {
                    showLibrary = true
                } label: {
                    Label("从相册导入", systemImage: "photo.on.rectangle")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                Button {
                    showSystemCamera = true
                } label: {
                    Label("拍照后手动矫正", systemImage: "crop")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
            }
            .buttonStyle(.bordered)
            .font(.subheadline)
        }
    }

    private var saveSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("保存到我的文档")
                .font(.headline)
            TextField(DocumentVaultStore.defaultTitle(category: template != nil ? .idCard : category, template: template), text: $title)
                .textFieldStyle(.roundedBorder)
                .focused($titleFocused)
                .submitLabel(.done)
                .onSubmit { titleFocused = false }
            if template == nil {
                Picker("分类", selection: $category) {
                    ForEach(DocumentCategory.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
            }
            if !collected.isEmpty {
                if qualityWarnings.isEmpty {
                    Label("本机画质校验通过：清晰度与曝光良好", systemImage: "checkmark.seal.fill")
                        .font(.caption)
                        .foregroundStyle(Color.green)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("检测到画质预警，建议核对或重拍", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.orange)
                        Text(qualityWarningSummary)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            Button {
                save()
            } label: {
                Label("保存文档", systemImage: "tray.and.arrow.down.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .tint(.indigo)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var privacyNote: some View {
        Label("扫描件默认仅保存在本机，不会自动上传云端。", systemImage: "lock.shield")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    // MARK: - Actions

    private func queueForCrop(_ images: [UIImage]) {
        guard !images.isEmpty else { return }
        cropQueue = images
        // 等待前一个系统弹窗完全关闭后再弹出矫正页。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            showCrop = true
        }
    }

    private func append(_ images: [UIImage]) {
        guard !images.isEmpty else { return }
        let startIndex = collected.count
        let added: [UIImage]
        if template != nil {
            let remaining = max(0, requiredSides - collected.count)
            added = Array(images.prefix(remaining))
        } else {
            added = images
        }
        collected.append(contentsOf: added)
        for (offset, img) in added.enumerated() {
            let pageIndex = startIndex + offset
            Task.detached(priority: .utility) {
                let warning = Self.evaluateScanQuality(img)
                await MainActor.run {
                    if let warning {
                        qualityWarnings[pageIndex] = warning
                    } else {
                        qualityWarnings.removeValue(forKey: pageIndex)
                    }
                }
            }
        }
    }

    private static func evaluateScanQuality(_ image: UIImage) -> String? {
        guard let cg = image.cgImage else { return "无法读取图像像素" }
        let w = 160, h = max(60, min(220, Int(Double(cg.height) / Double(max(1, cg.width)) * 160.0)))
        var gray = [UInt8](repeating: 0, count: w * h)
        let space = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(data: &gray, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: space, bitmapInfo: 0) else {
            return nil
        }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

        var sum: Double = 0
        var brightCount = 0
        var darkCount = 0
        var lapSum: Double = 0
        var lapSqSum: Double = 0
        let total = w * h

        for y in 0..<h {
            for x in 0..<w {
                let v = Double(gray[y * w + x])
                sum += v
                if v > 246 { brightCount += 1 }
                if v < 25 { darkCount += 1 }
                if x > 0 && x < w - 1 && y > 0 && y < h - 1 {
                    let lap = 4.0 * v
                        - Double(gray[y * w + (x - 1)])
                        - Double(gray[y * w + (x + 1)])
                        - Double(gray[(y - 1) * w + x])
                        - Double(gray[(y + 1) * w + x])
                    lapSum += lap
                    lapSqSum += lap * lap
                }
            }
        }
        let inner = Double(max(1, (w - 2) * (h - 2)))
        let meanLap = lapSum / inner
        let lapVar = max(0, lapSqSum / inner - meanLap * meanLap)
        let meanBright = sum / Double(max(1, total))
        let overRatio = Double(brightCount) / Double(max(1, total))
        let underRatio = Double(darkCount) / Double(max(1, total))

        let docParams = AgentPolicyStore.currentDocParamsSnapshot()
        var issues: [String] = []
        if lapVar < docParams.blurLaplacianThreshold { issues.append("画面偏模糊/可能失焦") }
        if overRatio > docParams.overexposedRatioThreshold && meanBright > 215 { issues.append("存在明显反光/过曝") }
        if underRatio > 0.55 || meanBright < docParams.darkLumaThreshold { issues.append("光线偏暗") }
        return issues.isEmpty ? nil : issues.joined(separator: "、")
    }

    private func save() {
        titleFocused = false
        if !qualityWarnings.isEmpty {
            confirmSaveWithWarning = true
            return
        }
        performSave()
    }

    private func performSave() {
        let finalCategory: DocumentCategory = template != nil ? .idCard : category
        if let document = store.createDocument(images: collected, title: title, category: finalCategory, template: template) {
            onSaved(document.id)
        }
    }
}
