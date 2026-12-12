import SwiftUI
import UIKit

private struct RedactionStroke: Identifiable {
    let id = UUID()
    var normalizedPoints: [CGPoint]
    var normalizedLineWidth: CGFloat
}

struct EvalContributionSheet: View {
    let sourceCrop: UIImage
    let resultCrop: UIImage?
    let originalText: String
    let targetText: String
    let engineUsed: String
    let provider: String
    let model: String
    let defaultScene: EvalSceneTag
    let defaultOutcome: EvalSampleOutcome

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var service = EvalSampleService.shared

    @State private var sceneTag: EvalSceneTag
    @State private var outcome: EvalSampleOutcome
    @State private var styleNote: String = ""
    @State private var strokes: [RedactionStroke] = []
    @State private var activeStroke: RedactionStroke?
    @State private var brushWidthRatio: CGFloat = 0.045
    @State private var includeResultCrop: Bool = true
    @State private var previewTarget: Int = 0 // 0 = 原图, 1 = 修改后
    @State private var agreedToConsent: Bool = false
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @State private var submittedSuccess = false
    @FocusState private var isNoteFocused: Bool

    init(
        sourceCrop: UIImage,
        resultCrop: UIImage?,
        originalText: String,
        targetText: String,
        engineUsed: String,
        provider: String,
        model: String,
        defaultScene: EvalSceneTag = .document,
        defaultOutcome: EvalSampleOutcome = .success
    ) {
        self.sourceCrop = sourceCrop
        self.resultCrop = resultCrop
        self.originalText = originalText
        self.targetText = targetText
        self.engineUsed = engineUsed
        self.provider = provider
        self.model = model
        self.defaultScene = defaultScene
        self.defaultOutcome = defaultOutcome
        _sceneTag = State(initialValue: defaultScene)
        _outcome = State(initialValue: defaultOutcome)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("在下方最小局部裁剪图上直接手指涂抹，可遮挡姓名、单号、价格等敏感信息；涂抹将同步应用到原图与修改后的图。")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        if resultCrop != nil {
                            Picker("当前画布", selection: $previewTarget) {
                                Text("原图（局部）").tag(0)
                                Text("修改后（局部）").tag(1)
                            }
                            .pickerStyle(.segmented)
                        }

                        redactionCanvas(image: (previewTarget == 1 ? (resultCrop ?? sourceCrop) : sourceCrop))
                            .frame(height: 205)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                            )

                        if let resultCrop {
                            HStack(spacing: 8) {
                                comparisonThumb(title: "原图", image: sourceCrop, highlighted: previewTarget == 0)
                                    .onTapGesture { previewTarget = 0 }
                                comparisonThumb(title: "修改后", image: resultCrop, highlighted: previewTarget == 1)
                                    .onTapGesture { previewTarget = 1 }
                            }
                        }

                        HStack(spacing: 12) {
                            Label("画笔", systemImage: "paintbrush.pointed.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Slider(value: $brushWidthRatio, in: 0.02...0.09)
                            Button("撤销") {
                                if !strokes.isEmpty { strokes.removeLast() }
                            }
                            .font(.caption)
                            .disabled(strokes.isEmpty)

                            Button("清空") {
                                strokes.removeAll()
                            }
                            .font(.caption)
                            .foregroundStyle(Color.red)
                            .disabled(strokes.isEmpty)
                        }

                        if resultCrop != nil {
                            Toggle("同时上传脱敏后的效果裁剪图（同步涂抹遮挡）", isOn: $includeResultCrop)
                                .font(.caption)
                        }
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("1. 核对并涂抹敏感信息（仅上传局部裁剪）")
                }

                Section("2. 标注场景与效果") {
                    Picker("场景分类", selection: $sceneTag) {
                        ForEach(EvalSceneTag.allCases) { tag in
                            Text(tag.displayName).tag(tag)
                        }
                    }

                    Picker("本次结果评价", selection: $outcome) {
                        ForEach(EvalSampleOutcome.allCases) { item in
                            Text(item.displayName).tag(item)
                        }
                    }

                    HStack(spacing: 8) {
                        TextField("一句话改进建议（选填，如：字体偏细/背景偏亮）", text: $styleNote)
                            .focused($isNoteFocused)
                            .submitLabel(.done)
                            .onSubmit { isNoteFocused = false }
                        if isNoteFocused {
                            Button("确认") {
                                isNoteFocused = false
                                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                            }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                }

                Section("3. 隐私与授权说明（v0.6.0）") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("• 仅上传上方展示的最小局部裁剪图与本次编排参数，绝不上传整张原图、相册历史或您的 API Key。")
                        Text("• 样本仅用于 SnapOCR 后台批量评测与轻量提示词/参数优化，不训练大模型权重。")
                        Text("• 数据保留于加密私有桶，您可随时在「我的 → 我的贡献记录」一键撤回并永久删除云端图片。")
                        Text("• 本月剩余贡献配额：\(service.inviteStatus.remainingQuota) / \(service.inviteStatus.quotaPerMonth)")
                            .foregroundStyle(Color.blue)
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                    Toggle("我已确认无敏感隐私信息，同意贡献此脱敏案例", isOn: $agreedToConsent)
                        .font(.footnote)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(Color.red)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("贡献脱敏案例")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSubmitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isNoteFocused {
                        Button("确认") {
                            isNoteFocused = false
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        }
                        .fontWeight(.semibold)
                    } else {
                        Button {
                            submit()
                        } label: {
                            if isSubmitting {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("同意并贡献").fontWeight(.semibold)
                            }
                        }
                        .disabled(!agreedToConsent || isSubmitting)
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("确认") {
                        isNoteFocused = false
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                    .fontWeight(.semibold)
                }
            }
            .alert("感谢贡献", isPresented: $submittedSuccess) {
                Button("完成") { dismiss() }
            } message: {
                Text("脱敏局部样本已加密提交，您随时可在「我的 → 我的贡献记录」中查看或撤回。")
            }
        }
    }

    private func comparisonThumb(title: String, image: UIImage, highlighted: Bool) -> some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                let rect = aspectFitRect(imageSize: image.size, in: geo.size)
                ZStack {
                    Color(.secondarySystemBackground)
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: geo.size.width, height: geo.size.height)
                    Canvas { context, _ in
                        for stroke in strokes {
                            guard !stroke.normalizedPoints.isEmpty else { continue }
                            var path = Path()
                            path.move(to: denormalize(stroke.normalizedPoints[0], in: rect))
                            for pt in stroke.normalizedPoints.dropFirst() {
                                path.addLine(to: denormalize(pt, in: rect))
                            }
                            let width = max(2, stroke.normalizedLineWidth * min(rect.width, rect.height))
                            context.stroke(path, with: .color(.black), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
                        }
                    }
                }
            }
            .frame(height: 68)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(highlighted ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: highlighted ? 2 : 1)
            )

            Text(title)
                .font(.caption2)
                .fontWeight(highlighted ? .semibold : .regular)
                .foregroundStyle(highlighted ? Color.accentColor : Color.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func redactionCanvas(image: UIImage) -> some View {
        GeometryReader { geo in
            let imageRect = aspectFitRect(imageSize: image.size, in: geo.size)
            ZStack {
                Color(.secondarySystemBackground)
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: geo.size.width, height: geo.size.height)

                Canvas { context, _ in
                    let allStrokes = strokes + (activeStroke.map { [$0] } ?? [])
                    for stroke in allStrokes {
                        guard !stroke.normalizedPoints.isEmpty else { continue }
                        var path = Path()
                        let first = denormalize(stroke.normalizedPoints[0], in: imageRect)
                        path.move(to: first)
                        for pt in stroke.normalizedPoints.dropFirst() {
                            path.addLine(to: denormalize(pt, in: imageRect))
                        }
                        let width = max(4, stroke.normalizedLineWidth * min(imageRect.width, imageRect.height))
                        context.stroke(
                            path,
                            with: .color(.black),
                            style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
                        )
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard imageRect.width > 1, imageRect.height > 1 else { return }
                            let nx = min(1, max(0, (value.location.x - imageRect.minX) / imageRect.width))
                            let ny = min(1, max(0, (value.location.y - imageRect.minY) / imageRect.height))
                            let pt = CGPoint(x: nx, y: ny)
                            if var current = activeStroke {
                                current.normalizedPoints.append(pt)
                                activeStroke = current
                            } else {
                                activeStroke = RedactionStroke(normalizedPoints: [pt], normalizedLineWidth: brushWidthRatio)
                            }
                        }
                        .onEnded { _ in
                            if let finished = activeStroke {
                                strokes.append(finished)
                                activeStroke = nil
                            }
                        }
                )
            }
        }
    }

    private func aspectFitRect(imageSize: CGSize, in container: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, container.width > 0, container.height > 0 else {
            return CGRect(origin: .zero, size: container)
        }
        let scale = min(container.width / imageSize.width, container.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(x: (container.width - w) / 2, y: (container.height - h) / 2, width: w, height: h)
    }

    private func denormalize(_ pt: CGPoint, in rect: CGRect) -> CGPoint {
        CGPoint(x: rect.minX + pt.x * rect.width, y: rect.minY + pt.y * rect.height)
    }

    private func bakeRedactions(onto image: UIImage) -> UIImage {
        guard !strokes.isEmpty else { return image }
        let normalized = image.normalizedUpImage()
        let size = normalized.size
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            normalized.draw(in: CGRect(origin: .zero, size: size))
            let cg = ctx.cgContext
            cg.setStrokeColor(UIColor.black.cgColor)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            for stroke in strokes {
                guard !stroke.normalizedPoints.isEmpty else { continue }
                let width = max(4, stroke.normalizedLineWidth * min(size.width, size.height))
                cg.setLineWidth(width)
                let first = CGPoint(x: stroke.normalizedPoints[0].x * size.width, y: stroke.normalizedPoints[0].y * size.height)
                cg.beginPath()
                cg.move(to: first)
                if stroke.normalizedPoints.count == 1 {
                    cg.addLine(to: CGPoint(x: first.x + 0.5, y: first.y + 0.5))
                } else {
                    for pt in stroke.normalizedPoints.dropFirst() {
                        cg.addLine(to: CGPoint(x: pt.x * size.width, y: pt.y * size.height))
                    }
                }
                cg.strokePath()
            }
        }
    }

    private func submit() {
        isSubmitting = true
        errorMessage = nil
        let bakedSource = bakeRedactions(onto: sourceCrop)
        let bakedResult = (includeResultCrop ? resultCrop : nil).map { bakeRedactions(onto: $0) }
        Task {
            do {
                try await service.contributeSample(
                    sceneTag: sceneTag,
                    sourceCrop: bakedSource,
                    resultCrop: bakedResult,
                    originalText: originalText,
                    targetText: targetText,
                    engineUsed: engineUsed,
                    provider: provider,
                    model: model,
                    outcome: outcome,
                    styleNote: styleNote
                )
                await MainActor.run {
                    isSubmitting = false
                    HapticFeedback.success()
                    submittedSuccess = true
                }
            } catch {
                await MainActor.run {
                    isSubmitting = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}

struct MyContributionsView: View {
    @ObservedObject private var service = EvalSampleService.shared
    @State private var errorMessage: String?
    @State private var withdrawTarget: EvalSampleRecord?
    @State private var isWithdrawing = false

    var body: some View {
        List {
            Section("受邀评测计划状态") {
                HStack {
                    Text("参与资格")
                    Spacer()
                    Text(service.inviteStatus.invited ? "已受邀" : "未开通")
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundStyle(service.inviteStatus.invited ? Color.green : Color.secondary)
                }
                if service.inviteStatus.invited {
                    HStack {
                        Text("本月配额")
                        Spacer()
                        Text("已贡献 \(service.inviteStatus.usedThisMonth) / \(service.inviteStatus.quotaPerMonth)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("我的贡献记录") {
                if service.isLoadingSamples {
                    HStack {
                        Spacer()
                        ProgressView("加载中…")
                        Spacer()
                    }
                } else if service.mySamples.isEmpty {
                    Text("暂无贡献记录。受邀账号可在改字或译图结果页点击「贡献脱敏案例」参与改进。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(service.mySamples) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(item.sceneDisplayName)
                                    .font(.subheadline)
                                    .fontWeight(.semibold)
                                Text("· \(item.outcomeDisplayName)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(item.statusDisplayName)
                                    .font(.caption2)
                                    .fontWeight(.semibold)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(
                                        (item.isWithdrawn ? Color.gray : Color.blue).opacity(0.14),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(item.isWithdrawn ? Color.secondary : Color.blue)
                            }
                            if !item.isWithdrawn && (!item.originalText.isEmpty || !item.targetText.isEmpty) {
                                Text("「\(item.originalText.prefix(24))」→「\(item.targetText.prefix(24))」")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            HStack {
                                Text(String(item.createdAt.prefix(19)).replacingOccurrences(of: "T", with: " "))
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                Spacer()
                                if !item.isWithdrawn {
                                    Button("撤回并删除", role: .destructive) {
                                        withdrawTarget = item
                                    }
                                    .font(.caption)
                                    .disabled(isWithdrawing)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }

            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(Color.red)
                }
            }
        }
        .navigationTitle("我的贡献记录")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await service.refreshInviteStatus()
            do {
                try await service.fetchMySamples()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        .refreshable {
            await service.refreshInviteStatus()
            do {
                try await service.fetchMySamples()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        .confirmationDialog(
            "撤回并删除该样本？",
            isPresented: Binding(
                get: { withdrawTarget != nil },
                set: { if !$0 { withdrawTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("确认撤回并永久删除云端图片", role: .destructive) {
                guard let target = withdrawTarget else { return }
                isWithdrawing = true
                errorMessage = nil
                Task {
                    do {
                        try await service.withdrawSample(id: target.id)
                        await MainActor.run { isWithdrawing = false }
                    } catch {
                        await MainActor.run {
                            isWithdrawing = false
                            errorMessage = error.localizedDescription
                        }
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("撤回后将立即删除云端私有存储中的裁剪图、清空文本备注，并排除出后续所有评测批次。")
        }
    }
}
