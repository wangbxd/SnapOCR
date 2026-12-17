import SwiftUI
import UIKit

private struct RedactionStroke: Identifiable {
    let id = UUID()
    var normalizedPoints: [CGPoint]
    var normalizedLineWidth: CGFloat
}

struct EvalContributionSheet: View {
    let sourceCrop: UIImage
    let previousCrop: UIImage?
    let resultCrop: UIImage?
    let originalText: String
    let targetText: String
    let engineUsed: String
    let provider: String
    let model: String
    let defaultScene: EvalSceneTag
    let defaultOutcome: EvalSampleOutcome
    let sessionHistory: [EvalSessionStep]

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var service = EvalSampleService.shared

    @State private var sceneTag: EvalSceneTag
    @State private var outcome: EvalSampleOutcome
    @State private var customIssueType: String = ""
    @State private var selectedIssueTags: Set<String> = []
    @State private var styleNote: String = ""
    @State private var strokes: [RedactionStroke] = []
    @State private var activeStroke: RedactionStroke?
    @State private var brushWidthRatio: CGFloat = 0.045
    @State private var includeResultCrop: Bool = true
    @State private var includeSessionHistory: Bool = true
    @State private var includeSelection = false
    @State private var usePreviousAsBefore: Bool = false
    @State private var previewTarget: Int = 0 // 0 = 原图, 1 = 修改后
    @State private var agreedToConsent: Bool = false
    @State private var allowMemoryReuse: Bool = false
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @State private var submittedSuccess = false
    @FocusState private var isNoteFocused: Bool

    private var activeSourceCrop: UIImage {
        if (usePreviousAsBefore || includeSelection), let previousCrop { return previousCrop }
        return sourceCrop
    }

    init(
        sourceCrop: UIImage,
        previousCrop: UIImage? = nil,
        resultCrop: UIImage?,
        originalText: String,
        targetText: String,
        engineUsed: String,
        provider: String,
        model: String,
        defaultScene: EvalSceneTag = .document,
        defaultOutcome: EvalSampleOutcome = .success,
        sessionHistory: [EvalSessionStep] = []
    ) {
        self.sourceCrop = sourceCrop
        self.previousCrop = previousCrop
        self.resultCrop = resultCrop
        self.originalText = originalText
        self.targetText = targetText
        self.engineUsed = engineUsed
        self.provider = provider
        self.model = model
        self.defaultScene = defaultScene
        self.defaultOutcome = defaultOutcome
        self.sessionHistory = sessionHistory
        _sceneTag = State(initialValue: defaultScene)
        _includeSessionHistory = State(initialValue: !sessionHistory.isEmpty)
        _outcome = State(initialValue: defaultOutcome)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(defaultScene.isPhoto ? "将提交下方展示的画面，可能包含整图。请分别核对修改前后两张图，涂抹会同步遮挡相同位置。" : "在局部裁剪图上涂抹遮挡敏感信息，修改前后同步遮挡。")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        if sessionHistory.last?.editSelection != nil {
                            Toggle("附带本轮操作选区", isOn: $includeSelection)
                                .onChange(of: includeSelection) { _, enabled in if enabled { previewTarget = 0 } }
                            if includeSelection {
                                Text("粉色是实际修改区，青色是原始笔迹。黑色脱敏区会同时遮住选区。")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }

                        if previousCrop != nil && !includeSelection {
                            Picker("修改前基准", selection: $usePreviousAsBefore) {
                                Text("初始原图").tag(false)
                                Text("上一轮结果").tag(true)
                            }
                            .pickerStyle(.segmented)
                        }

                        if resultCrop != nil {
                            Picker("当前画布", selection: $previewTarget) {
                                Text(includeSelection ? "本轮输入" : (usePreviousAsBefore ? "上一轮" : "初始原图")).tag(0)
                                Text("修改后").tag(1)
                            }
                            .pickerStyle(.segmented)
                        }

                        redactionCanvas(image: (previewTarget == 1 ? (resultCrop ?? activeSourceCrop) : activeSourceCrop))
                            .frame(height: 205)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                            )

                        if let resultCrop {
                            HStack(spacing: 8) {
                                comparisonThumb(title: includeSelection ? "本轮输入" : (usePreviousAsBefore ? "上一轮" : "初始原图"), image: activeSourceCrop, highlighted: previewTarget == 0)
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
                            Toggle("同时上传脱敏后的效果图（同步涂抹遮挡）", isOn: $includeResultCrop)
                                .font(.caption)
                        }
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("1. 核对并涂抹敏感信息")
                }

                Section("2. 标注场景与效果") {
                    Picker("场景分类", selection: $sceneTag) {
                        ForEach(EvalSceneTag.allCases.filter {
                            if defaultScene.isPhoto || defaultScene == .translation { return $0 == defaultScene }
                            return EvalSceneTag.textScenes.contains($0) || $0 == .ocrPost
                        }) { tag in
                            Text(tag.displayName).tag(tag)
                        }
                    }

                    Picker("本次结果评价", selection: $outcome) {
                        ForEach(EvalSampleOutcome.allCases) { item in
                            Text(item.displayName).tag(item)
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("快捷异常标签（可多选，也可下方自定义填写）")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(sceneTag == .ocrPost
                                        ? ["误删正常字", "行尾多出伪字", "散碎字漏过滤", "场景识别错了"]
                                        : (sceneTag == .docScan
                                           ? ["切边不准", "增强发灰", "黑白字迹太淡", "清晰度误报", "反光漏报"]
                                           : ["多余线条/残影", "误改主体", "背景畸变", "构图变形", "色彩异常", "边缘不自然"]), id: \.self) { tag in
                                    let active = selectedIssueTags.contains(tag)
                                    Button {
                                        if active { selectedIssueTags.remove(tag) } else { selectedIssueTags.insert(tag) }
                                    } label: {
                                        Text(active ? "✓ \(tag)" : tag)
                                            .font(.caption2.weight(active ? .semibold : .regular))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(
                                                active ? Color.orange.opacity(0.22) : Color(.tertiarySystemGroupedBackground),
                                                in: Capsule()
                                            )
                                            .foregroundStyle(active ? Color.orange : Color.primary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        TextField("自定义问题/场景分类（选填，如：多出红线/遮挡变形）", text: $customIssueType)
                            .font(.subheadline)
                            .focused($isNoteFocused)
                            .submitLabel(.done)
                            .onSubmit { isNoteFocused = false }
                    }
                    .padding(.vertical, 2)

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

                if !sessionHistory.isEmpty {
                    Section("2.5 附带本次修改会话历史（共 \(sessionHistory.count) 轮）") {
                        Toggle("附带纯文字指令与模型轨迹（不含整图，助视觉 Agent 精准复盘）", isOn: $includeSessionHistory)
                            .font(.caption)
                        if includeSessionHistory {
                            ForEach(sessionHistory) { step in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("第 \(step.step) 轮 · \(step.operation) \(step.model.isEmpty ? "" : "(\(step.model))")")
                                        .font(.caption.weight(.semibold))
                                    if !step.instruction.isEmpty {
                                        Text("指令：\(step.instruction)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    if !step.notice.isEmpty {
                                        Text("回读：\(step.notice)")
                                            .font(.caption2)
                                            .foregroundStyle(Color.orange)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }
                }

                Section("3. 隐私与授权说明") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(defaultScene.isPhoto ? "• 上传上方脱敏画面、操作类型、模型和评价。后台可能将所选内容交给百炼图文复盘或 DeepSeek 文本分析。" : "• 仅上传上方展示的最小局部裁剪图与本次编排参数，绝不上传整张原图、相册历史或您的 API Key。")
                        Text("• 样本仅用于 SnapOCR 后台批量评测与轻量提示词/参数优化，不训练大模型权重。")
                        Text("• 数据保留于加密私有桶，您可随时在「我的 → 我的贡献记录」一键撤回并永久删除云端图片。")
                        Text("• 本月剩余贡献配额：\(service.inviteStatus.remainingQuota) / \(service.inviteStatus.quotaPerMonth)")
                            .foregroundStyle(Color.blue)
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                    Toggle("我已确认无敏感隐私信息，同意贡献此脱敏案例", isOn: $agreedToConsent)
                        .font(.footnote)

                    Toggle("允许提炼脱敏通用经验用于后续相似场景辅助（默认关闭，不共享原图与会话，随时可停用或撤回）", isOn: $allowMemoryReuse)
                        .font(.caption)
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
                Text("脱敏样本已提交，您随时可在「我的 → 我的贡献记录」中查看或撤回。")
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
                    if includeSelection && previewTarget == 0, let step = sessionHistory.last {
                        if let area = step.editSelection {
                            context.fill(area.overlay(in: imageRect), with: .color(.pink.opacity(0.42)))
                        }
                        if let brush = step.brushSelection {
                            context.fill(brush.overlay(in: imageRect), with: .color(.cyan.opacity(0.65)))
                        }
                    }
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

    private func contributionHistory() -> [EvalSessionStep] {
        let steps = includeSessionHistory ? sessionHistory : Array(sessionHistory.suffix(1))
        return steps.map { step in
            var exported = includeSessionHistory ? step : EvalSessionStep(
                step: step.step, operation: step.operation, provider: "", model: "", instruction: "", notice: "")
            exported.editSelection = nil
            exported.brushSelection = nil
            if includeSelection, step.id == sessionHistory.last?.id {
                let size = activeSourceCrop.size
                let redactions = PhotoSelection.render(size) { context in
                    context.setStrokeColor(UIColor.black.cgColor)
                    context.setFillColor(UIColor.black.cgColor)
                    context.setLineCap(.round)
                    context.setLineJoin(.round)
                    for stroke in strokes {
                        let points = stroke.normalizedPoints.map {
                            CGPoint(x: $0.x * size.width, y: $0.y * size.height)
                        }
                        guard let first = points.first else { continue }
                        let padding = 3 * max(size.width, size.height) / CGFloat(EvalSelectionGrid.side)
                        let width = max(4, stroke.normalizedLineWidth * min(size.width, size.height)) + padding
                        if points.allSatisfy({ $0 == first }) {
                            context.fillEllipse(in: CGRect(x: first.x - width / 2, y: first.y - width / 2,
                                                           width: width, height: width))
                        } else {
                            context.setLineWidth(width)
                            context.addLines(between: points)
                            context.strokePath()
                        }
                    }
                }
                exported.editSelection = step.editSelection?.removing(redactions)
                exported.brushSelection = step.brushSelection?.removing(redactions)
            }
            return exported
        }.filter { includeSessionHistory || $0.editSelection != nil || $0.brushSelection != nil }
    }

    private func submit() {
        isSubmitting = true
        errorMessage = nil
        let bakedSource = bakeRedactions(onto: activeSourceCrop)
        let bakedResult = (includeResultCrop ? resultCrop : nil).map { bakeRedactions(onto: $0) }
        let customTags = Array(selectedIssueTags).sorted()
        let trimmedCustom = customIssueType.trimmingCharacters(in: .whitespacesAndNewlines)
        let sceneOverrideTag = (sceneTag != defaultScene && !defaultScene.isPhoto)
            ? "[scene_override: \(defaultScene.rawValue)->\(sceneTag.rawValue)]"
            : ""
        let issuePrefixParts = customTags + (trimmedCustom.isEmpty ? [] : [trimmedCustom])
        let mergedNote: String = {
            let trimmedNote = styleNote.trimmingCharacters(in: .whitespacesAndNewlines)
            var parts: [String] = []
            if !sceneOverrideTag.isEmpty { parts.append(sceneOverrideTag) }
            if !issuePrefixParts.isEmpty { parts.append("[异常分类：\(issuePrefixParts.joined(separator: "、"))]") }
            if !trimmedNote.isEmpty { parts.append(trimmedNote) }
            return parts.joined(separator: " ")
        }()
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
                    styleNote: String(mergedNote.prefix(300)),
                    sessionHistory: contributionHistory(),
                    allowMemoryReuse: allowMemoryReuse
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
    @State private var infoMessage: String?
    @State private var withdrawTarget: EvalSampleRecord?
    @State private var isWithdrawing = false
    @State private var applyReason: String = ""
    @State private var isApplying = false
    @FocusState private var isReasonFocused: Bool

    var body: some View {
        List {
            Section("受邀评测计划状态") {
                HStack {
                    Text("参与资格")
                    Spacer()
                    Text(service.inviteStatus.invited ? "已受邀" : (service.inviteStatus.requestStatus == "pending" ? "审核中" : "未开通"))
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundStyle(
                            service.inviteStatus.invited
                                ? Color.green
                                : (service.inviteStatus.requestStatus == "pending" ? Color.orange : Color.secondary)
                        )
                }
                if service.inviteStatus.invited {
                    HStack {
                        Text("本月配额")
                        Spacer()
                        Text("已贡献 \(service.inviteStatus.usedThisMonth) / \(service.inviteStatus.quotaPerMonth)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Text("「待学习队列」表示脱敏样本已入队，达到该场景学习门槛后由后台自动纳入学习；处理前随时可撤回删除。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if service.inviteStatus.requestStatus == "pending" {
                    Text("你的贡献用户申请已提交，正在等待管理员审批。审批通过后下拉刷新即可生效。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    if service.inviteStatus.requestStatus == "rejected" {
                        Text("上次申请未通过\(service.inviteStatus.requestNote.isEmpty ? "" : "：\(service.inviteStatus.requestNote)")，你可以补充说明后重新申请。")
                            .font(.caption)
                            .foregroundStyle(Color.orange)
                    }
                    HStack(spacing: 8) {
                        TextField("填写申请理由（选填，如常拍小票/包装改字）", text: $applyReason)
                            .focused($isReasonFocused)
                            .submitLabel(.done)
                            .onSubmit { isReasonFocused = false }
                        if isReasonFocused {
                            Button("确认") {
                                isReasonFocused = false
                                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                            }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                    Button {
                        isReasonFocused = false
                        isApplying = true
                        errorMessage = nil
                        infoMessage = nil
                        Task {
                            do {
                                try await service.requestContributorInvite(reason: applyReason)
                                await MainActor.run {
                                    isApplying = false
                                    applyReason = ""
                                    infoMessage = "申请已提交，请等待管理员在 App 中审批。"
                                }
                            } catch {
                                await MainActor.run {
                                    isApplying = false
                                    errorMessage = error.localizedDescription
                                }
                            }
                        }
                    } label: {
                        HStack {
                            Spacer()
                            if isApplying {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("申请成为贡献用户").fontWeight(.semibold)
                            }
                            Spacer()
                        }
                    }
                    .disabled(isApplying)
                }
                if let infoMessage {
                    Text(infoMessage)
                        .font(.caption)
                        .foregroundStyle(Color.green)
                }
            }

            if service.inviteStatus.invited {
                TrialFeedbackView()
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
                                    HStack(spacing: 12) {
                                        Button("停用记忆复用") {
                                            isWithdrawing = true
                                            errorMessage = nil
                                            Task {
                                                do {
                                                    try await service.revokeSampleMemoryReuse(id: item.id)
                                                    await MainActor.run { isWithdrawing = false }
                                                } catch {
                                                    await MainActor.run {
                                                        isWithdrawing = false
                                                        errorMessage = error.localizedDescription
                                                    }
                                                }
                                            }
                                        }
                                        .font(.caption)
                                        .disabled(isWithdrawing)

                                        Button("撤回并删除", role: .destructive) {
                                            withdrawTarget = item
                                        }
                                        .font(.caption)
                                        .disabled(isWithdrawing)
                                    }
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


private enum AdminConsoleTab: String, CaseIterable, Identifiable {
    case requests = "贡献审批"
    case learning = "学习中心"
    case logs = "升级日志"
    case policies = "策略 JSON"

    var id: String { rawValue }
}

struct AdminConsoleView: View {
    @ObservedObject private var service = EvalSampleService.shared
    @State private var selectedTab: AdminConsoleTab = .learning
    @State private var overview: AdminOverviewData = .empty
    @State private var isLoading = true
    @State private var isActing = false
    @State private var errorMessage: String?
    @State private var infoMessage: String?
    @State private var expandedLogIDs: Set<String> = []
    @State private var expandedPolicyVersions: Set<String> = []
    @State private var showingBackendAIConfig = false
    @State private var showingSampleQuery = false
    @State private var showingQuotaManager = false

    var body: some View {
        VStack(spacing: 0) {
            Picker("管理模块", selection: $selectedTab) {
                ForEach(AdminConsoleTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color(.systemGroupedBackground))

            List {
                if let infoMessage {
                    Section {
                        Text(infoMessage)
                            .font(.caption)
                            .foregroundStyle(Color.green)
                    }
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(Color.red)
                    }
                }

                if isLoading {
                    HStack {
                        Spacer()
                        ProgressView("加载管理员数据…")
                        Spacer()
                    }
                } else {
                    switch selectedTab {
                    case .requests:
                        requestsSection
                    case .learning:
                        learningCenter
                    case .logs:
                        logsSection
                    case .policies:
                        policiesSection
                    }
                }
            }
            .refreshable {
                await reload()
            }
        }
        .navigationTitle("管理员控制台")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await reload()
        }
        .sheet(isPresented: $showingBackendAIConfig) {
            AdminBackendAIConfigView()
        }
        .sheet(isPresented: $showingSampleQuery) {
            AdminSampleQuerySheet()
        }
        .sheet(isPresented: $showingQuotaManager) {
            AdminQuotaConfigSheet()
        }
    }

    @ViewBuilder
    private var learningCenter: some View {
        Section("后台管理与查询") {
            Button {
                showingSampleQuery = true
            } label: {
                Label("贡献样本查询（按时间/用户/场景/全查）", systemImage: "doc.text.magnifyingglass")
            }
            Button {
                showingQuotaManager = true
            } label: {
                Label("贡献月配额与级别管理（全员/分级/单人）", systemImage: "person.3.sequence.fill")
            }
            Button {
                showingBackendAIConfig = true
            } label: {
                Label("后台 AI 模型与 Vault 密钥配置", systemImage: "slider.horizontal.3")
            }
        }
        if overview.heads.isEmpty {
            Text("学习中心尚未连接，请检查后台版本并刷新。")
        }
        ForEach(overview.heads) { head in
            Section(head.title) {
                AgentVersionActions(head: head, apply: changeLearning).id(head.revision)
                ForEach(overview.learning.filter { $0.agent == head.agent }) { row in
                    LearningSceneRow(row: row, apply: changeLearning)
                        .id(row.revision)
                }
            }
            .disabled(isActing)
        }
        Text("按场景累计待处理样本。保存后所有设备共用新门槛，达标即排队。已领取的任务沿用原门槛。下拉刷新进度。")
            .font(.footnote).foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var requestsSection: some View {
        Section("配额与样本快速管理") {
            Button {
                showingQuotaManager = true
            } label: {
                Label("调整贡献月配额与用户级别（全员/分级）", systemImage: "person.3.sequence.fill")
            }
            Button {
                showingSampleQuery = true
            } label: {
                Label("查询用户贡献样本内容", systemImage: "doc.text.magnifyingglass")
            }
        }
        Section("贡献用户申请列表（\(overview.requests.count)）") {
            if overview.requests.isEmpty {
                Text("暂无贡献用户申请。普通用户可在「我的 → 我的贡献记录」发起申请。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(overview.requests) { req in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(req.applicantDisplay)
                                .font(.subheadline)
                                .fontWeight(.semibold)
                            Spacer()
                            Text(req.statusDisplayName)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    (req.status == "pending" ? Color.orange : (req.status == "approved" ? Color.green : Color.gray)).opacity(0.15),
                                    in: Capsule()
                                )
                                .foregroundStyle(
                                    req.status == "pending" ? Color.orange : (req.status == "approved" ? Color.green : Color.secondary)
                                )
                        }
                        if !req.accountContact.isEmpty {
                            Text("账号：\(req.accountContact)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if !req.reason.isEmpty {
                            Text("理由：\(req.reason)")
                                .font(.caption)
                                .foregroundStyle(.primary)
                        }
                        Text(String(req.createdAt.prefix(19)).replacingOccurrences(of: "T", with: " "))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)

                        if req.status == "pending" {
                            HStack(spacing: 10) {
                                Button {
                                    review(req.id, approve: true)
                                } label: {
                                    Text("批准（30条/月）")
                                        .font(.caption.weight(.semibold))
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(isActing)

                                Button(role: .destructive) {
                                    review(req.id, approve: false)
                                } label: {
                                    Text("拒绝")
                                        .font(.caption.weight(.semibold))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(isActing)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    @ViewBuilder
    private var logsSection: some View {
        Section("轻量编排 Agent 升级详细日志（\(overview.upgradeLogs.count)）") {
            if overview.upgradeLogs.isEmpty {
                Text("暂无升级日志。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(overview.upgradeLogs) { log in
                    let isExpanded = expandedLogIDs.contains(log.id)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(log.candidateVersion.isEmpty ? "巡检记录" : "v\(log.candidateVersion)")
                                .font(.subheadline)
                                .fontWeight(.bold)
                            if !log.baselineVersion.isEmpty {
                                Text("← v\(log.baselineVersion)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(log.triggerDisplayName)
                                .font(.caption2)
                                .foregroundStyle(Color.blue)
                        }
                        Text(log.summary)
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 10) {
                            Text("阶段：\(log.rolloutStage)")
                            if log.sampleCount > 0 {
                                Text("样本：\(log.sampleCount) 条")
                            }
                            Spacer()
                            Text(String(log.createdAt.prefix(19)).replacingOccurrences(of: "T", with: " "))
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                        Button {
                            if isExpanded { expandedLogIDs.remove(log.id) } else { expandedLogIDs.insert(log.id) }
                        } label: {
                            Label(isExpanded ? "收起候选策略 JSON 对比" : "展开查看自动改写策略 JSON", systemImage: isExpanded ? "chevron.up" : "doc.text.magnifyingglass")
                                .font(.caption2.weight(.semibold))
                        }
                        .buttonStyle(.borderless)

                        if isExpanded {
                            ScrollView(.horizontal, showsIndicators: true) {
                                Text(log.diffPrettyJSON)
                                    .font(.system(size: 11, design: .monospaced))
                                    .textSelection(.enabled)
                                    .padding(8)
                            }
                            .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    @ViewBuilder
    private var policiesSection: some View {
        Section("全部策略版本（\(overview.policies.count)）") {
            ForEach(overview.policies) { pol in
                let isExpanded = expandedPolicyVersions.contains(pol.version)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("v\(pol.version)")
                            .font(.subheadline)
                            .fontWeight(.bold)
                        Spacer()
                        Text(pol.stageDisplayName)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                (pol.rolloutStage == "production" ? Color.green : (pol.rolloutStage == "canary_invited" ? Color.orange : Color.gray)).opacity(0.15),
                                in: Capsule()
                            )
                            .foregroundStyle(
                                pol.rolloutStage == "production" ? Color.green : (pol.rolloutStage == "canary_invited" ? Color.orange : Color.secondary)
                            )
                    }
                    if !pol.notes.isEmpty {
                        Text(pol.notes)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 10) {
                        Button {
                            if isExpanded { expandedPolicyVersions.remove(pol.version) } else { expandedPolicyVersions.insert(pol.version) }
                        } label: {
                            Text(isExpanded ? "收起 JSON" : "查看策略 JSON")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                    }

                    if isExpanded {
                        ScrollView(.horizontal, showsIndicators: true) {
                            Text(pol.prettyPolicyJSON)
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                                .padding(8)
                        }
                        .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func reload() async {
        isLoading = true
        errorMessage = nil
        do {
            let data = try await service.fetchAdminOverview()
            await MainActor.run {
                overview = data
                isLoading = false
            }
        } catch {
            await MainActor.run {
                errorMessage = error.localizedDescription
                isLoading = false
            }
        }
    }

    private func review(_ requestID: String, approve: Bool) {
        isActing = true
        errorMessage = nil
        infoMessage = nil
        Task {
            do {
                try await service.reviewInviteRequest(requestID: requestID, approve: approve)
                await reload()
                await MainActor.run {
                    isActing = false
                    infoMessage = approve ? "已批准该用户成为贡献用户。" : "已拒绝该申请。"
                }
            } catch {
                await MainActor.run {
                    isActing = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func changeLearning(_ subject: String, _ revision: String, _ action: String, _ value: String) {
        guard !isActing else { return }
        isActing = true
        infoMessage = nil
        Task {
            defer { isActing = false }
            do {
                try await service.updateLearning(subject: subject, revision: revision, action: action, value: value)
                infoMessage = action == "threshold" ? "学习门槛已保存为 \(value) 条" : "操作已完成"
                await reload()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct TrialFeedbackView: View {
    @ObservedObject private var store = AgentPolicyStore.shared
    @State private var votes: [String: Int] = [:]
    @State private var busy = false
    @State private var failed = false

    var body: some View {
        Section {
            if let loaded = store.activePolicy?.version {
                ForEach(votes.keys.sorted(), id: \.self) { agent in
                    VStack(alignment: .leading) {
                        Text(agent == "photo" ? "图片灰度体验" : "文字灰度体验").bold()
                        Text(loaded.components(separatedBy: " / ").dropFirst(agent == "photo" ? 1 : 0).first ?? "").font(.caption)
                        HStack {
                            ForEach([1, -1], id: \.self) { rating in
                                let selected = votes[agent] == rating
                                Button((selected ? "✓ " : "") + (rating == 1 ? "有改善" : "有退步")) {
                                    Task { await submit(loaded, agent, selected ? 0 : rating) }
                                }.buttonStyle(.bordered).disabled(busy)
                            }
                        }
                        Text("再次点击可撤销，仅提交当前版本的评价。").font(.caption)
                    }
                }
                if failed {
                    Button("灰度反馈不可用，点此刷新") { Task { await submit(loaded) } }
                }
            }
        }.task(id: store.activePolicy?.version) {
            votes = [:]
            if let loaded = store.activePolicy?.version, loaded.contains(" / ") { await submit(loaded) }
        }
    }

    private func submit(_ loaded: String, _ agent: String? = nil, _ rating: Int = 0) async {
        busy = true
        defer { busy = false }
        do {
            let result = try await EvalSampleService.shared.trialFeedback(loaded, agent: agent, rating: rating)
            guard loaded == store.activePolicy?.version else { return }
            votes = result
            failed = false
        } catch { failed = true }
    }
}

private struct AgentVersionActions: View {
    let head: LearningHead
    let apply: (String, String, String, String) -> Void
    @State private var pending: (String, String, String)?
    @State private var showingReports = false
    @State private var showingMemory = false
    @State private var showingHybrid = false

    private func action(_ label: String, _ key: String, _ version: String) -> some View {
        Button(label) { pending = (label, key, version) }
            .buttonStyle(.bordered).controlSize(.small)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("正式版 \(head.live)", systemImage: "checkmark.seal")
                .font(.subheadline.bold())
            Text("近 7 天处理样本 · UTC+8").font(.caption)
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(head.trend, id: \.day) { item in
                    VStack(spacing: 3) {
                        Text(String(item.total))
                        Capsule().fill(Color.accentColor)
                            .frame(width: 9, height: 40 * CGFloat(item.total) / CGFloat(max(1, head.trend.map(\.total).max() ?? 1)))
                        Text(item.day).minimumScaleFactor(0.6).lineLimit(1)
                    }.frame(maxWidth: .infinity)
                }
            }.font(.caption2)
            HStack(spacing: 6) {
                Button("对照实测") { showingReports = true }
                    .buttonStyle(.bordered).controlSize(.small)
                Button("记忆归因") { showingMemory = true }
                    .buttonStyle(.bordered).controlSize(.small)
                Button("混合复盘") { showingHybrid = true }
                    .buttonStyle(.bordered).controlSize(.small)
            }
            if let trial = head.trial {
                Text("受邀灰度 \(trial)").font(.caption)
                Text("有改善 \(head.positive) · 有退步 \(head.negative)").font(.caption)
                HStack {
                    action("转正", "promote", trial)
                    action("撤销灰度", "discard", trial)
                }
            } else {
                if let draft = head.draft {
                    Text("候选草稿 \(draft)").font(.caption)
                    action("放弃草稿", "discard_draft", draft)
                }
                if let previous = head.previous { action("回滚至 \(previous)", "rollback", previous) }
            }
        }
        .sheet(isPresented: $showingReports) { AgentComparisonReportsView(head: head, apply: apply) }
        .sheet(isPresented: $showingMemory) { AdminMemoryCenterView(agent: head.agent) }
        .sheet(isPresented: $showingHybrid) { AdminHybridReviewView(agent: head.agent) }
        .alert("确认修改\(head.title)？", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { item in
            Button("确认") { apply(head.agent, head.revision, item.1, item.2) }
            Button("取消", role: .cancel) {}
        } message: { item in
            Text("\(item.0) · \(item.2)\n仅影响当前 Agent。")
        }
    }
}

private struct LearningSceneRow: View {
    let row: LearningScene
    let apply: (String, String, String, String) -> Void
    @State private var limit: Int
    @State private var confirmation = false
    @State private var resuming = false

    init(row: LearningScene, apply: @escaping (String, String, String, String) -> Void) {
        self.row = row
        self.apply = apply
        _limit = State(initialValue: row.threshold)
    }

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 10) {
                Stepper("每满 \(limit) 条学习", value: $limit, in: 1...30)
                Button("保存门槛") { resuming = false; confirmation = true }
                    .buttonStyle(.borderedProminent).disabled(limit == row.threshold)
                if row.state == "review" {
                    Button("核查后恢复") { resuming = true; confirmation = true }.buttonStyle(.bordered)
                }
                Text("已处理 \(row.processed) 条 · 附图 \(row.images) 张 · 异常 \(row.failures) 次")
                if let recent = row.recent, let path = row.lastPath {
                    Text("近期批量（新→旧） \(recent.map { String($0) }.joined(separator: " · "))\n最近路径 \(path)")
                } else { Text("暂无可追溯的学习记录") }
            }
            .font(.footnote).padding(.vertical, 8)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(row.title).font(.subheadline)
                    Spacer()
                    Text("\(row.pending) / \(row.threshold)").monospacedDigit()
                }
                ProgressView(value: Double(min(row.pending, row.threshold)), total: Double(row.threshold))
                Text(row.status).font(.caption).foregroundStyle(.secondary)
            }
        }
        .alert(resuming ? "恢复\(row.title)学习？" : "\(row.title)改为每满 \(limit) 条学习？", isPresented: $confirmation) {
            Button("确认") { apply(row.scene, row.revision, resuming ? "resume" : "threshold", String(limit)) }
            Button("取消", role: .cancel) {}
        } message: {
            Text(resuming ? "请先核对之前的任务和计费记录，重复调用可能再次计费。" : "当前待处理 \(row.pending) 条。达到新门槛将自动排队，模型调用可能计费。")
        }
    }
}

private struct AgentComparisonReportsView: View {
    let head: LearningHead
    let apply: (String, String, String, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var auth = AuthManager.shared
    @State private var reports: [AgentComparisonReport] = []
    @State private var problem: String?
    @State private var infoMessage: String?
    @State private var loaded = false
    @State private var confirmTrial: String?
    @State private var switchEnabled = false
    @State private var ceilingCnyText = "18"
    @State private var totalCnyText = "18"
    @State private var validDays = 30
    @State private var savingConfig = false

    var body: some View {
        NavigationStack {
            List {
                if let infoMessage { Text(infoMessage).font(.caption).foregroundStyle(Color.green) }
                if let problem { Text(problem).foregroundStyle(Color.red) }

                Section("实测总开关与预算上限（人民币）") {
                    Toggle("开启百炼生图对照实测", isOn: $switchEnabled)
                    HStack {
                        Text("单批上限（元）").font(.footnote)
                        Spacer()
                        TextField("18", text: $ceilingCnyText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 90)
                    }
                    HStack {
                        Text("累计总上限（元）").font(.footnote)
                        Spacer()
                        TextField("30", text: $totalCnyText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 90)
                    }
                    Stepper("授权有效天数：\(validDays) 天", value: $validDays, in: 1...365)
                        .font(.footnote)
                    Text("后台自动准备并校验固定测试集。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("保存实测开关与预算") {
                        saveComparisonConfig()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(savingConfig)
                }

                if !loaded { ProgressView() }
                if loaded && reports.isEmpty { Text("暂无实测。授权与预算配置完成后，后台会自动领取草稿。") }
                ForEach(reports) { report in
                    Section(report.statusLabel) {
                        Text("\(report.baseline) → \(report.candidate)")
                        Text("\(report.setName) · \(report.model)").font(.caption)
                        Text("预算预留 \(cny(report.reservedMicrocny)) / \(cny(report.ceilingMicrocny))")
                            .font(.caption)
                        if let amount = report.estimatedMicrocny {
                            Text("用量估算 \(cny(amount)) · \(report.unpriced) 次待核账").font(.caption)
                        } else if report.unpriced > 0 {
                            Text("\(report.unpriced) 次待核账").font(.caption)
                        }
                        if report.ready, head.trial == nil, head.draft == report.candidate, head.live == report.baseline {
                            Button("提交灰度") { confirmTrial = report.candidate }
                        }
                        ForEach(report.scenes) { scene in
                            DisclosureGroup(scene.title) {
                                Text("有效配对 \(scene.paired)/\(scene.expected) · 失败 \(scene.failures) · 已评 \(scene.reviewed)")
                                Text("累计耗时 \((scene.elapsedMs ?? 0) / 1000) 秒 · 预留 \(cny(scene.reservedMicrocny ?? 0))")
                                Text("新版减旧版 · OCR \(delta(scene.ocrDelta)) · SSIM \(delta(scene.ssimDelta)) · 盲评分 \(delta(scene.reviewDelta))")
                                ForEach(report.cases.filter { $0.scene == scene.scene }) { sample in
                                    if sample.status == "complete" {
                                        NavigationLink {
                                            AgentComparisonCaseView(batch: report.id, sample: sample.id, reload: load)
                                        } label: {
                                            Text(sample.id + (sample.reviewed ? " · 已评" : sample.regression ? " · 退化" : ""))
                                        }
                                    } else {
                                        Text(sample.id + (sample.status == "pending" ? " · 未生成" : " · 缺失"))
                                    }
                                }
                            }.font(.caption)
                        }
                    }
                }
            }
            .navigationTitle(head.title + "对照实测")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .alert("确认提交受邀灰度？", isPresented: Binding(
                get: { confirmTrial != nil }, set: { if !$0 { confirmTrial = nil } }
            ), presenting: confirmTrial) { version in
                Button("提交") {
                    dismiss()
                    apply(head.agent, head.revision, "trial", version)
                }
                Button("取消", role: .cancel) {}
            } message: { Text($0) }
            .task { await load() }
            .refreshable { await load() }
        }
        .onChange(of: auth.currentUser?.id) { _, _ in dismiss() }
    }

    private func load() async {
        do {
            async let r = EvalSampleService.shared.comparisonReports(agent: head.agent)
            async let cfgs = EvalSampleService.shared.fetchAdminComparisonConfigs()
            reports = try await r
            if let cfg = try? await cfgs.first(where: { $0.agent == head.agent }) {
                switchEnabled = cfg.enabled
                ceilingCnyText = String(format: "%.2f", Double(cfg.ceilingMicrocny) / 1_000_000.0)
                totalCnyText = String(format: "%.2f", Double(cfg.totalMicrocny) / 1_000_000.0)
            }
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
        loaded = true
    }

    private func saveComparisonConfig() {
        guard let ceiling = Double(ceilingCnyText.trimmingCharacters(in: .whitespaces)),
              let total = Double(totalCnyText.trimmingCharacters(in: .whitespaces)),
              ceiling > 0, total >= ceiling else {
            problem = "请输入有效的人民币预算（总上限须 ≥ 单批上限且 > 0）。"
            return
        }
        savingConfig = true
        infoMessage = nil
        problem = nil
        Task {
            defer { savingConfig = false }
            do {
                try await EvalSampleService.shared.upsertAdminComparisonConfig(
                    agent: head.agent,
                    enabled: switchEnabled,
                    ceilingCny: ceiling,
                    totalCny: total,
                    validDays: validDays
                )
                infoMessage = switchEnabled ? "已开启实测并保存预算上限（¥\(ceilingCnyText) / 总 ¥\(totalCnyText)）。" : "已关闭实测并保存预算配置。"
                await load()
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private func cny(_ units: Int) -> String {
        (Double(units) / 1_000_000).formatted(.currency(code: "CNY").precision(.fractionLength(2...4)))
    }

    private func delta(_ value: Double?) -> String {
        value?.formatted(.number.precision(.fractionLength(3))) ?? "—"
    }
}

private struct AgentComparisonCaseView: View {
    let batch: String
    let sample: String
    let reload: () async -> Void
    @State private var pictures: AgentComparisonImages?
    @State private var problem: String?
    @State private var a = 0
    @State private var b = 0
    @State private var protection: Bool?
    @State private var saving = false

    var body: some View {
        List {
            if let problem { Text(problem).foregroundStyle(.red) }
            if let pictures {
                Section("编辑要求") { Text(pictures.instruction) }
                Section {
                    HStack(alignment: .top, spacing: 4) {
                        comparisonImage("原图", pictures.source)
                        comparisonImage(label("A", variant: pictures.aVariant), pictures.a)
                        comparisonImage(label("B", variant: pictures.aVariant == nil ? nil : pictures.aVariant == "new" ? "old" : "new"), pictures.b)
                    }
                }
                if pictures.reviewable {
                    Section("盲评") {
                        Text("分别按完成度、自然度与保留细节打分。1 分为失败，3 分为可用，5 分为优秀。")
                            .font(.caption)
                        rating("A", score: $a)
                        rating("B", score: $b)
                        Picker("两张图的保护区域均完好", selection: $protection) {
                            Text("请选择").tag(Bool?.none)
                            Text("是").tag(Bool?.some(true))
                            Text("否").tag(Bool?.some(false))
                        }
                        Button("提交盲评") { Task { await save() } }
                            .disabled(saving || a == 0 || b == 0 || protection == nil)
                    }
                }
                if let old = pictures.oldMetrics, let new = pictures.newMetrics {
                    Section("自动指标") {
                        Text("旧版 · " + old.description)
                        Text("新版 · " + new.description)
                    }
                }
            } else if problem == nil {
                ProgressView()
            }
        }
        .navigationTitle(sample)
        .task { await load() }
        .task(id: pictures?.secondsRemaining) {
            while let remaining = pictures?.secondsRemaining, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(min(remaining, 120)))
                if !Task.isCancelled { await load() }
            }
        }
        .onDisappear { pictures = nil }
    }

    private func comparisonImage(_ title: String, _ encoded: String) -> some View {
        VStack {
            Text(title).font(.caption)
            if let data = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters),
               let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFit().accessibilityLabel(title)
            }
        }.frame(maxWidth: .infinity)
    }

    private func label(_ name: String, variant: String?) -> String {
        guard let variant else { return name }
        return variant == "old" ? "旧版" : "新版"
    }

    private func rating(_ label: String, score: Binding<Int>) -> some View {
        Picker("\(label) 效果", selection: score) {
            Text("请选择").tag(0)
            ForEach(1...5, id: \.self) { Text("\($0) 分").tag($0) }
        }
    }

    private func load() async {
        do {
            let result = try await EvalSampleService.shared.comparisonImages(batch: batch, sample: sample)
            if !Task.isCancelled { pictures = result; problem = nil }
        } catch {
            pictures = nil
            problem = error.localizedDescription
        }
    }

    private func save() async {
        guard let protection else { return }
        saving = true
        defer { saving = false }
        do {
            try await EvalSampleService.shared.rateComparison(batch: batch, sample: sample, a: a, b: b, protected: protection)
            await load()
            await reload()
        } catch {
            problem = error.localizedDescription
        }
    }
}

private struct AdminMemoryCenterView: View {
    let agent: String
    @Environment(\.dismiss) private var dismiss
    @State private var overview: AdminMemoryOverview?
    @State private var busy = false
    @State private var errorMessage: String?

    private var agentTitle: String { agent == "photo" ? "图片 Agent" : "文字 Agent" }

    var body: some View {
        NavigationStack {
            List {
                if let errorMessage {
                    Section {
                        Text(errorMessage).font(.caption).foregroundStyle(Color.red)
                    }
                }
                if let overview {
                    if let cfg = overview.configs.first(where: { $0.agent == agent }) {
                        Section("检索开关与缓存版本") {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(agentTitle) 经验记忆检索")
                                        .font(.subheadline.weight(.semibold))
                                    Text("生效 \(cfg.activeCount) · 待审 \(cfg.pendingCount) · 待归因 \(cfg.uncertainCount) · 缓存纪元 #\(cfg.cacheEpoch)")
                                        .font(.caption2)
                                        .foregroundStyle(Color.secondary)
                                }
                                Spacer()
                                Button(cfg.enabled ? "一键停用" : "开启检索") {
                                    runAction("toggle_agent", agent, cfg.enabled ? "false" : "true")
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(cfg.enabled ? Color.orange : Color.green)
                                .controlSize(.small)
                                .disabled(busy)
                            }
                        }
                    }

                    let pendingAttrs = overview.uncertainAttributions.filter { $0.agent == agent }
                    Section("待人工核对归因（\(pendingAttrs.count)）") {
                        if pendingAttrs.isEmpty {
                            Text("暂无待核对的不确定多轮归因。").font(.caption).foregroundStyle(Color.secondary)
                        } else {
                            ForEach(pendingAttrs) { item in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("\(EvalSceneTag(rawValue: item.scene)?.displayName ?? item.scene) · \(item.turnCount) 轮")
                                        .font(.caption.weight(.semibold))
                                    Text(item.summary).font(.caption2).foregroundStyle(Color.secondary)
                                    HStack(spacing: 6) {
                                        ForEach([("纠错", "correction"), ("重试", "retry"), ("撤销", "undo"), ("新需求", "new_request")], id: \.1) { label, code in
                                            Button(label) {
                                                runAction("resolve_attribution", item.id, code)
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.mini)
                                            .disabled(busy)
                                        }
                                    }
                                }
                                .padding(.vertical, 3)
                            }
                        }
                    }

                    let items = overview.memories.filter { $0.agent == agent }
                    Section("脱敏案例记忆库（\(items.count)）") {
                        if items.isEmpty {
                            Text("暂无已提炼的脱敏经验记忆。").font(.caption).foregroundStyle(Color.secondary)
                        } else {
                            ForEach(items) { mem in
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack {
                                        Text(mem.title).font(.caption.weight(.semibold))
                                        Spacer()
                                        Text("\(mem.statusLabel) · 命中 \(mem.hitCount)")
                                            .font(.caption2)
                                            .foregroundStyle(mem.status == "active" ? Color.green : Color.secondary)
                                    }
                                    Text(mem.lesson).font(.caption2).foregroundStyle(Color.primary)
                                    HStack(spacing: 8) {
                                        if mem.status != "active" {
                                            Button("审核启用") { runAction("approve_memory", mem.id, "") }
                                                .buttonStyle(.borderedProminent).controlSize(.mini).disabled(busy)
                                        }
                                        if mem.status == "active" {
                                            Button("停用") { runAction("disable_memory", mem.id, "") }
                                                .buttonStyle(.bordered).controlSize(.mini).disabled(busy)
                                        }
                                        Button("删除", role: .destructive) { runAction("delete_memory", mem.id, "") }
                                            .buttonStyle(.bordered).controlSize(.mini).disabled(busy)
                                    }
                                }
                                .padding(.vertical, 3)
                            }
                        }
                    }

                    Section("撤回与清理追踪（\(overview.recentCleanups.count)）") {
                        if overview.recentCleanups.isEmpty {
                            Text("暂无撤回或注销清理记录。").font(.caption).foregroundStyle(Color.secondary)
                        } else {
                            ForEach(overview.recentCleanups.prefix(10)) { log in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(log.reason) · 清理 \(log.removedMemoryCount) 条 · 缓存纪元 #\(log.newCacheEpoch)")
                                        .font(.caption2.weight(.semibold))
                                    Text(String(log.cleanedAt.prefix(19)).replacingOccurrences(of: "T", with: " "))
                                        .font(.caption2)
                                        .foregroundStyle(Color.secondary)
                                }
                            }
                        }
                    }
                } else {
                    ProgressView("正在加载记忆库…")
                }
            }
            .navigationTitle("\(agentTitle) · 记忆库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .task { await reload() }
            .refreshable { await reload() }
        }
    }

    private func reload() async {
        do {
            overview = try await EvalSampleService.shared.fetchAdminMemoryOverview()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runAction(_ action: String, _ target: String, _ value: String) {
        busy = true
        errorMessage = nil
        Task {
            defer { busy = false }
            do {
                try await EvalSampleService.shared.performAdminMemoryAction(action: action, target: target, value: value)
                await reload()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct AdminHybridReviewView: View {
    let agent: String
    @Environment(\.dismiss) private var dismiss
    @State private var overview: AdminHybridOverview?
    @State private var manualPreview: AdminHybridManualPreview?
    @State private var busy = false
    @State private var errorMessage: String?

    private var agentTitle: String { agent == "photo" ? "图片 Agent" : "文字 Agent" }

    var body: some View {
        NavigationStack {
            List {
                if let errorMessage {
                    Section { Text(errorMessage).font(.caption).foregroundStyle(Color.red) }
                }
                if let overview, let cfg = overview.configs.first(where: { $0.agent == agent }) {
                    Section("全局复盘进度与核心摘要") {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("累计新样本 \(cfg.learnedSinceGlobal) / \(cfg.globalSampleThreshold)（历史总计 \(cfg.totalLearnedSamples) 条）")
                                .font(.subheadline.weight(.semibold))
                            ProgressView(value: Double(min(cfg.learnedSinceGlobal, cfg.globalSampleThreshold)), total: Double(max(1, cfg.globalSampleThreshold)))
                            Text("核心摘要：\(cfg.summaryVersion.map { "v\($0)" } ?? "冷启动（暂无）")\(cfg.summaryNeedsRegen ? " · 待重建" : "") · 典型失败库 \(cfg.activeFailureCount) 条")
                                .font(.caption2)
                                .foregroundStyle(Color.secondary)
                        }
                        HStack(spacing: 10) {
                            Button("手动全局复盘预览") {
                                busy = true
                                errorMessage = nil
                                Task {
                                    defer { busy = false }
                                    do {
                                        manualPreview = try await EvalSampleService.shared.previewManualGlobalReview(agent: agent, revision: cfg.revision)
                                    } catch {
                                        errorMessage = error.localizedDescription
                                    }
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(busy || !cfg.globalReviewEnabled)

                            if cfg.summaryVersion != nil {
                                Button("回滚摘要", role: .destructive) {
                                    runHybridAction("rollback_summary", revision: cfg.revision)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(busy)
                            }
                        }
                    }

                    Section("独立功能开关（关闭可退回纯增量模式）") {
                        Toggle("历史经验检索（成功 \(cfg.successRefLimit) / 失败 \(cfg.failureRefLimit)）", isOn: Binding(
                            get: { cfg.historyRetrievalEnabled },
                            set: { runHybridAction("update_config", revision: cfg.revision, payload: ["history_retrieval_enabled": $0]) }
                        ))
                        .disabled(busy)
                        Toggle("专项复盘（\(cfg.specialWindowDays) 天内满 \(cfg.specialRepeatThreshold) 独立案例）", isOn: Binding(
                            get: { cfg.specialReviewEnabled },
                            set: { runHybridAction("update_config", revision: cfg.revision, payload: ["special_review_enabled": $0]) }
                        ))
                        .disabled(busy)
                        Toggle("全局复盘（满 \(cfg.globalSampleThreshold) 条新样本自动触发）", isOn: Binding(
                            get: { cfg.globalReviewEnabled },
                            set: { runHybridAction("update_config", revision: cfg.revision, payload: ["global_review_enabled": $0]) }
                        ))
                        .disabled(busy)
                    }

                    let runs = overview.runs.filter { $0.agent == agent }
                    Section("复盘与混合学习记录（\(runs.count)）") {
                        if runs.isEmpty {
                            Text("暂无复盘任务记录。").font(.caption).foregroundStyle(Color.secondary)
                        } else {
                            ForEach(runs) { run in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text("\(run.modeLabel) · \(run.status)").font(.caption.weight(.semibold))
                                        Spacer()
                                        Text(String(format: "¥%.4f", Double(run.estimatedMicrocny) / 1_000_000.0))
                                            .font(.caption2).foregroundStyle(Color.secondary)
                                    }
                                    Text("新增 \(run.newSampleCount) · 成功引用 \(run.successRefCount) · 失败引用 \(run.failureRefCount) · 基线 \(run.baselineVersion)")
                                        .font(.caption2).foregroundStyle(Color.secondary)
                                    if !run.triggerReasons.isEmpty {
                                        Text("触发原因：\(run.triggerReasons.joined(separator: "、"))")
                                            .font(.caption2).foregroundStyle(Color.secondary)
                                    }
                                    if !run.blockReason.isEmpty {
                                        Text("拦截/失败原因：\(run.blockReason)").font(.caption2).foregroundStyle(Color.orange)
                                    }
                                }
                                .padding(.vertical, 3)
                            }
                        }
                    }
                } else {
                    ProgressView("正在加载混合学习配置…")
                }
            }
            .navigationTitle("\(agentTitle) · 混合与复盘")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
            .task { await reload() }
            .refreshable { await reload() }
            .alert("确认发起手动全局复盘？", isPresented: Binding(
                get: { manualPreview != nil }, set: { if !$0 { manualPreview = nil } }
            ), presenting: manualPreview) { preview in
                Button("确认入队") {
                    if let rev = overview?.configs.first(where: { $0.agent == agent })?.revision {
                        runHybridAction("trigger_manual_global", revision: rev)
                    }
                }
                Button("取消", role: .cancel) {}
            } message: { preview in
                let cost = String(format: "¥%.4f", Double(preview.estimatedMicrocny) / 1_000_000.0)
                Text("覆盖 \(preview.scenes.count) 个场景，当前累计新样本 \(preview.learnedSinceGlobal) 条，预计摘要/归并费用约 \(cost)。仅影响\(agentTitle)。")
            }
        }
    }

    private func reload() async {
        do {
            overview = try await EvalSampleService.shared.fetchAdminHybridOverview()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runHybridAction(_ action: String, revision: String, payload: [String: Any] = [:]) {
        busy = true
        errorMessage = nil
        Task {
            defer { busy = false }
            do {
                _ = try await EvalSampleService.shared.performAdminHybridAction(action: action, agent: agent, revision: revision, payload: payload)
                await reload()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct AdminBackendAIConfigView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var cfg: AdminBackendAIConfig?
    @State private var vlmEnabled = true
    @State private var vlmModel = "qwen-vl-max"
    @State private var vlmBaseUrl = "https://dashscope.aliyuncs.com/compatible-mode/v1"
    @State private var textEnabled = true
    @State private var textModel = "deepseek-chat"
    @State private var textBaseUrl = "https://api.deepseek.com/v1"
    @State private var comparisonModel = "wan2.7-image-pro"
    @State private var maxVisualPairs = 5
    @State private var timeoutSeconds = 45
    @State private var newDashscopeKey = ""
    @State private var newDeepseekKey = ""
    @State private var busy = false
    @State private var infoMessage: String?
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                if let infoMessage {
                    Section { Text(infoMessage).font(.caption).foregroundStyle(Color.green) }
                }
                if let errorMessage {
                    Section { Text(errorMessage).font(.caption).foregroundStyle(Color.red) }
                }
                if let cfg {
                    Section("百炼图文复盘（VLM 主通道）") {
                        Toggle("启用图文复盘", isOn: $vlmEnabled)
                        TextField("VLM 模型名（如 qwen-vl-max）", text: $vlmModel).autocorrectionDisabled().textInputAutocapitalization(.never)
                        TextField("HTTPS 接口地址", text: $vlmBaseUrl).autocorrectionDisabled().textInputAutocapitalization(.never)
                    }
                    Section("DeepSeek 文本回退通道") {
                        Toggle("启用文本回退", isOn: $textEnabled)
                        TextField("文本模型名（如 deepseek-chat）", text: $textModel).autocorrectionDisabled().textInputAutocapitalization(.never)
                        TextField("HTTPS 接口地址", text: $textBaseUrl).autocorrectionDisabled().textInputAutocapitalization(.never)
                    }
                    Section("对照修图与执行参数") {
                        TextField("对照修图模型", text: $comparisonModel).autocorrectionDisabled().textInputAutocapitalization(.never)
                        Stepper("单批最多附图：\(maxVisualPairs) 组", value: $maxVisualPairs, in: 0...10)
                        Stepper("请求超时：\(timeoutSeconds) 秒", value: $timeoutSeconds, in: 15...180, step: 5)
                        Button("保存模型与参数配置") { saveConfig(revision: cfg.revision) }
                            .disabled(busy)
                    }
                    Section("API Key 安全托管（只写不回传，默认走服务器 Secrets）") {
                        Text("百炼密钥：\(cfg.vlmSecretMask.isEmpty ? "使用服务器环境变量" : "Vault \(cfg.vlmSecretMask)")")
                            .font(.caption).foregroundStyle(Color.secondary)
                        SecureField("输入新百炼 API Key（留空点清除回退环境变量）", text: $newDashscopeKey)
                        Button("更新/清除百炼密钥") { rotateSecret(slot: "dashscope_api_key", secret: newDashscopeKey, revision: cfg.revision) }
                            .disabled(busy || !cfg.vaultAvailable)

                        Text("DeepSeek 密钥：\(cfg.textSecretMask.isEmpty ? "使用服务器环境变量" : "Vault \(cfg.textSecretMask)")")
                            .font(.caption).foregroundStyle(Color.secondary)
                        SecureField("输入新 DeepSeek API Key（留空点清除回退环境变量）", text: $newDeepseekKey)
                        Button("更新/清除 DeepSeek 密钥") { rotateSecret(slot: "deepseek_api_key", secret: newDeepseekKey, revision: cfg.revision) }
                            .disabled(busy || !cfg.vaultAvailable)
                    }
                } else {
                    ProgressView("正在加载后台 AI 配置…")
                }
            }
            .navigationTitle("后台 AI 模型配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
            .task { await reload() }
        }
    }

    private func reload() async {
        do {
            let loaded = try await EvalSampleService.shared.fetchAdminBackendAIConfig()
            cfg = loaded
            vlmEnabled = loaded.vlmEnabled
            vlmModel = loaded.vlmModel
            vlmBaseUrl = loaded.vlmBaseUrl
            textEnabled = loaded.textFallbackEnabled
            textModel = loaded.textModel
            textBaseUrl = loaded.textBaseUrl
            comparisonModel = loaded.comparisonModel
            maxVisualPairs = loaded.maxVisualPairs
            timeoutSeconds = loaded.requestTimeoutSeconds
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func saveConfig(revision: String) {
        busy = true
        infoMessage = nil
        errorMessage = nil
        Task {
            defer { busy = false }
            do {
                try await EvalSampleService.shared.updateAdminBackendAIConfig(revision: revision, payload: [
                    "vlm_enabled": vlmEnabled,
                    "vlm_model": vlmModel.trimmingCharacters(in: .whitespacesAndNewlines),
                    "vlm_base_url": vlmBaseUrl.trimmingCharacters(in: .whitespacesAndNewlines),
                    "text_fallback_enabled": textEnabled,
                    "text_model": textModel.trimmingCharacters(in: .whitespacesAndNewlines),
                    "text_base_url": textBaseUrl.trimmingCharacters(in: .whitespacesAndNewlines),
                    "comparison_model": comparisonModel.trimmingCharacters(in: .whitespacesAndNewlines),
                    "max_visual_pairs": maxVisualPairs,
                    "request_timeout_seconds": timeoutSeconds
                ])
                infoMessage = "后台 AI 配置已保存，下次自动巡检立即生效。"
                await reload()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func rotateSecret(slot: String, secret: String, revision: String) {
        busy = true
        infoMessage = nil
        errorMessage = nil
        Task {
            defer { busy = false }
            do {
                try await EvalSampleService.shared.setAdminBackendSecret(slot: slot, secret: secret, revision: revision)
                newDashscopeKey = ""
                newDeepseekKey = ""
                infoMessage = secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "已清除 Vault 密钥，回退服务器环境变量。" : "密钥已加密写入 Supabase Vault。"
                await reload()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct AdminSampleQuerySheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var userQuery = ""
    @State private var selectedScene = "all"
    @State private var selectedStatus = "all"
    @State private var timeRange = 0 // 0=全部, 1=近7天, 2=近30天, 3=自定义
    @State private var fromDate = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? Date()
    @State private var toDate = Date()
    @State private var results: [AdminQueriedSample] = []
    @State private var loading = false
    @State private var errorMessage: String?
    @State private var selectedSample: AdminQueriedSample?

    var body: some View {
        NavigationStack {
            List {
                Section("筛选条件") {
                    TextField("用户信息（邮箱 / 昵称 / UUID，留空查全部）", text: $userQuery)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    Picker("场景类型", selection: $selectedScene) {
                        Text("全部场景").tag("all")
                        ForEach(EvalSceneTag.allCases) { tag in
                            Text(tag.displayName).tag(tag.rawValue)
                        }
                    }

                    Picker("样本状态", selection: $selectedStatus) {
                        Text("全部状态").tag("all")
                        Text("待学习队列").tag("pending_review")
                        Text("已入评测集").tag("approved")
                        Text("未采纳").tag("rejected")
                        Text("已撤回").tag("withdrawn")
                    }

                    Picker("时间范围", selection: $timeRange) {
                        Text("全部时间").tag(0)
                        Text("近 7 天").tag(1)
                        Text("近 30 天").tag(2)
                        Text("自定义").tag(3)
                    }
                    .pickerStyle(.segmented)

                    if timeRange == 3 {
                        DatePicker("开始时间", selection: $fromDate, displayedComponents: [.date, .hourAndMinute])
                        DatePicker("结束时间", selection: $toDate, displayedComponents: [.date, .hourAndMinute])
                    }

                    HStack(spacing: 12) {
                        Button {
                            Task { await runQuery() }
                        } label: {
                            Label("执行查询", systemImage: "magnifyingglass")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(loading)

                        Button("重置全查") {
                            userQuery = ""
                            selectedScene = "all"
                            selectedStatus = "all"
                            timeRange = 0
                            Task { await runQuery() }
                        }
                        .buttonStyle(.bordered)
                        .disabled(loading)
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage).font(.caption).foregroundStyle(Color.red)
                    }
                }

                Section("查询结果（共 \(results.count) 条）") {
                    if loading {
                        HStack { Spacer(); ProgressView("查询贡献样本中…"); Spacer() }
                    } else if results.isEmpty {
                        Text("暂无匹配的贡献记录。").font(.caption).foregroundStyle(.secondary)
                    } else {
                        ForEach(results) { item in
                            Button {
                                selectedSample = item
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack {
                                        Text("\(item.sceneDisplayName) · \(item.outcomeDisplayName)")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Spacer()
                                        Text(item.statusDisplayName)
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(Color.accentColor.opacity(0.15), in: Capsule())
                                    }
                                    HStack(spacing: 6) {
                                        Text(item.userNickname)
                                            .font(.caption.weight(.medium))
                                        Text("[\(item.contributorTier)]")
                                            .font(.caption2)
                                            .foregroundStyle(Color.orange)
                                        if !item.userEmail.isEmpty && item.userEmail != item.userNickname {
                                            Text(item.userEmail)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    if !item.originalText.isEmpty || !item.targetText.isEmpty {
                                        Text("「\(item.originalText)」→「\(item.targetText)」")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    } else if let firstStep = item.sessionHistory?.first, !firstStep.instruction.isEmpty {
                                        Text("指令：\(firstStep.instruction)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                    HStack {
                                        Text(item.createdAt.prefix(19).replacingOccurrences(of: "T", with: " "))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        if let count = item.sessionHistory?.count, count > 0 {
                                            Text("\(count) 轮对话")
                                                .font(.caption2)
                                                .foregroundStyle(Color.accentColor)
                                        }
                                    }
                                }
                                .padding(.vertical, 3)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .navigationTitle("贡献样本查询")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .task { await runQuery() }
            .sheet(item: $selectedSample) { sample in
                AdminSampleDetailSheet(sample: sample)
            }
        }
    }

    private func runQuery() async {
        loading = true
        errorMessage = nil
        defer { loading = false }
        let now = Date()
        let start: Date?
        let end: Date?
        switch timeRange {
        case 1:
            start = Calendar.current.date(byAdding: .day, value: -7, to: now)
            end = now
        case 2:
            start = Calendar.current.date(byAdding: .day, value: -30, to: now)
            end = now
        case 3:
            start = fromDate
            end = toDate
        default:
            start = nil
            end = nil
        }
        do {
            results = try await EvalSampleService.shared.queryAdminEvalSamples(
                scene: selectedScene,
                userQuery: userQuery,
                status: selectedStatus,
                fromDate: start,
                toDate: end
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct AdminSampleDetailSheet: View {
    let sample: AdminQueriedSample
    @Environment(\.dismiss) private var dismiss
    @State private var sourceImg: UIImage?
    @State private var resultImg: UIImage?
    @State private var loadingImages = true
    @State private var showFullCompare = false

    var body: some View {
        NavigationStack {
            List {
                Section("基本信息") {
                    LabeledContent("贡献用户", value: "\(sample.userNickname) (\(sample.contributorTier))")
                    if !sample.userEmail.isEmpty { LabeledContent("邮箱", value: sample.userEmail) }
                    LabeledContent("场景 / 评价", value: "\(sample.sceneDisplayName) · \(sample.outcomeDisplayName)")
                    LabeledContent("状态", value: sample.statusDisplayName)
                    LabeledContent("引擎 / 模型", value: "\(sample.provider.isEmpty ? sample.engineUsed : sample.provider) \(sample.model)")
                    LabeledContent("提交时间", value: sample.createdAt.prefix(19).replacingOccurrences(of: "T", with: " "))
                    if !sample.styleNote.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("用户备注").font(.caption).foregroundStyle(.secondary)
                            Text(sample.styleNote).font(.footnote)
                        }
                    }
                    if !sample.originalText.isEmpty || !sample.targetText.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("文字变更").font(.caption).foregroundStyle(.secondary)
                            Text("「\(sample.originalText)」→「\(sample.targetText)」").font(.footnote)
                        }
                    }
                }

                Section("脱敏图片对照（点击可全屏缩放）") {
                    if loadingImages {
                        HStack { Spacer(); ProgressView("正在加载脱敏图片…"); Spacer() }
                    } else {
                        if let sourceImg, let resultImg {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("左右拖动滑动对比（原图 ↔ 修改后）")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                CompareSliderView(originalImage: sourceImg, editedImage: resultImg)
                                    .frame(height: 260)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                Button {
                                    showFullCompare = true
                                } label: {
                                    Label("全屏双指缩放查看原图与修改后", systemImage: "arrow.up.left.and.arrow.down.right")
                                        .font(.caption.weight(.semibold))
                                }
                            }
                        }
                        if let sourceImg {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("修改前（脱敏）").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                if let step = sample.sessionHistory?.last, step.editSelection != nil || step.brushSelection != nil {
                                    Text("粉色：实际修改区 · 青色：原始笔迹").font(.caption2).foregroundStyle(.secondary)
                                }
                                Image(uiImage: sourceImg).resizable().scaledToFit()
                                    .overlay {
                                        if let step = sample.sessionHistory?.last,
                                           step.editSelection != nil || step.brushSelection != nil {
                                            Canvas { context, size in
                                                let rect = CGRect(origin: .zero, size: size)
                                                if let area = step.editSelection {
                                                    context.fill(area.overlay(in: rect), with: .color(.pink.opacity(0.42)))
                                                }
                                                if let brush = step.brushSelection {
                                                    context.fill(brush.overlay(in: rect), with: .color(.cyan.opacity(0.65)))
                                                }
                                            }
                                        }
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 160)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                    .onTapGesture { showFullCompare = true }
                            }
                        } else {
                            Text("未能加载修改前图片（可能已撤回或路径失效）").font(.caption).foregroundStyle(.secondary)
                        }
                        if let resultImg {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("修改后（脱敏）").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                Image(uiImage: resultImg).resizable().scaledToFit()
                                    .frame(maxWidth: .infinity, minHeight: 160)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                    .onTapGesture { showFullCompare = true }
                            }
                        }
                    }
                }

                if let history = sample.sessionHistory, !history.isEmpty {
                    Section("多轮修改会话历史（共 \(history.count) 轮）") {
                        ForEach(history) { step in
                            VStack(alignment: .leading, spacing: 3) {
                                Text("第 \(step.step) 轮 · \(step.operation) \(step.model.isEmpty ? "" : "(\(step.model))")")
                                    .font(.caption.weight(.semibold))
                                if !step.instruction.isEmpty {
                                    Text("指令：\(step.instruction)").font(.caption).foregroundStyle(.secondary)
                                }
                                if !step.notice.isEmpty {
                                    Text("回读：\(step.notice)").font(.caption2).foregroundStyle(Color.orange)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
            .navigationTitle("贡献样本详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .fullScreenCover(isPresented: $showFullCompare) {
                if let src = sourceImg {
                    FullScreenImagePreview(originalImage: src, editedImage: resultImg ?? src)
                }
            }
            .task {
                loadingImages = true
                async let s = EvalSampleService.shared.fetchAdminSampleImage(path: sample.sourceCropPath)
                async let r: UIImage? = {
                    if let path = sample.resultCropPath, !path.isEmpty {
                        return await EvalSampleService.shared.fetchAdminSampleImage(path: path)
                    }
                    return nil
                }()
                sourceImg = await s
                resultImg = await r
                loadingImages = false
            }
        }
    }
}

private struct AdminQuotaConfigSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var config: AdminQuotaConfig?
    @State private var allocationMode = "global"
    @State private var globalQuotaText = "200"
    @State private var l1QuotaText = "50"
    @State private var l2QuotaText = "150"
    @State private var l3QuotaText = "300"
    @State private var loading = true
    @State private var saving = false
    @State private var infoMessage: String?
    @State private var errorMessage: String?
    @State private var editingContributor: AdminContributorQuotaItem?
    @State private var editTier = "L1"
    @State private var editCustomQuota = ""

    var body: some View {
        NavigationStack {
            List {
                if let infoMessage {
                    Section { Text(infoMessage).font(.caption).foregroundStyle(Color.green) }
                }
                if let errorMessage {
                    Section { Text(errorMessage).font(.caption).foregroundStyle(Color.red) }
                }

                if loading {
                    HStack { Spacer(); ProgressView("加载配额配置…"); Spacer() }
                } else {
                    Section {
                        Picker("分配模式", selection: $allocationMode) {
                            Text("全员统一配额").tag("global")
                            Text("按级别分配").tag("tiered")
                        }
                        .pickerStyle(.segmented)

                        if allocationMode == "global" {
                            HStack {
                                Text("全员每月配额")
                                Spacer()
                                TextField("200", text: $globalQuotaText)
                                    .keyboardType(.numberPad)
                                    .multilineTextAlignment(.trailing)
                                    .frame(width: 90)
                                Text("条/月").font(.caption).foregroundStyle(.secondary)
                            }
                        } else {
                            HStack {
                                Text("L1 普通贡献者")
                                Spacer()
                                TextField("50", text: $l1QuotaText)
                                    .keyboardType(.numberPad)
                                    .multilineTextAlignment(.trailing)
                                    .frame(width: 90)
                                Text("条/月").font(.caption).foregroundStyle(.secondary)
                            }
                            HStack {
                                Text("L2 进阶贡献者")
                                Spacer()
                                TextField("150", text: $l2QuotaText)
                                    .keyboardType(.numberPad)
                                    .multilineTextAlignment(.trailing)
                                    .frame(width: 90)
                                Text("条/月").font(.caption).foregroundStyle(.secondary)
                            }
                            HStack {
                                Text("L3 核心贡献者")
                                Spacer()
                                TextField("300", text: $l3QuotaText)
                                    .keyboardType(.numberPad)
                                    .multilineTextAlignment(.trailing)
                                    .frame(width: 90)
                                Text("条/月").font(.caption).foregroundStyle(.secondary)
                            }
                        }

                        Button {
                            Task { await saveGlobalPolicy() }
                        } label: {
                            if saving {
                                ProgressView()
                            } else {
                                Text("保存并同步给所有贡献用户")
                                    .fontWeight(.semibold)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(saving)
                    } header: {
                        Text("全局 / 分级月配额规则")
                    } footer: {
                        Text("切换为「全员统一配额」时所有未单设覆盖的用户共享同一上限；切换为「按级别分配」时按 L1/L2/L3 自动生效（1–10000）。")
                    }

                    Section("受邀贡献用户级别与配额（\(config?.contributors.count ?? 0)）") {
                        ForEach(config?.contributors ?? []) { member in
                            Button {
                                editingContributor = member
                                editTier = member.contributorTier
                                editCustomQuota = member.customQuotaOverride.map(String.init) ?? ""
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(member.nickname)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                            Text(member.contributorTier)
                                                .font(.caption2.weight(.bold))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.orange.opacity(0.18), in: Capsule())
                                                .foregroundStyle(Color.orange)
                                            if member.customQuotaOverride != nil {
                                                Text("单人覆写")
                                                    .font(.caption2)
                                                    .foregroundStyle(Color.blue)
                                            }
                                        }
                                        if !member.email.isEmpty && member.email != member.nickname {
                                            Text(member.email).font(.caption2).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    VStack(alignment: .trailing, spacing: 2) {
                                        Text("\(member.usedThisMonth) / \(member.effectiveQuota)")
                                            .font(.subheadline.monospacedDigit())
                                            .foregroundStyle(.primary)
                                        Text("点此调级/覆写").font(.caption2).foregroundStyle(Color.accentColor)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .navigationTitle("贡献配额与级别管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .task { await reload() }
            .sheet(item: $editingContributor) { member in
                NavigationStack {
                    Form {
                        Section("用户：\(member.nickname)") {
                            Picker("贡献级别", selection: $editTier) {
                                Text("L1 普通贡献者").tag("L1")
                                Text("L2 进阶贡献者").tag("L2")
                                Text("L3 核心贡献者").tag("L3")
                            }
                            HStack {
                                Text("单人专属月配额（选填）")
                                Spacer()
                                TextField("留空按规则生效", text: $editCustomQuota)
                                    .keyboardType(.numberPad)
                                    .multilineTextAlignment(.trailing)
                                    .frame(width: 120)
                            }
                        }
                        Section {
                            Button("保存该用户配置") {
                                Task {
                                    saving = true
                                    defer { saving = false }
                                    do {
                                        let overrideVal = Int(editCustomQuota.trimmingCharacters(in: .whitespaces))
                                        config = try await EvalSampleService.shared.setAdminContributorTier(
                                            userId: member.userId,
                                            tier: editTier,
                                            customQuota: overrideVal
                                        )
                                        infoMessage = "已更新「\(member.nickname)」为 \(editTier) 级别。"
                                        editingContributor = nil
                                    } catch {
                                        errorMessage = error.localizedDescription
                                    }
                                }
                            }
                            .disabled(saving)
                        }
                    }
                    .navigationTitle("调整用户级别与配额")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("取消") { editingContributor = nil } }
                    }
                }
            }
        }
    }

    private func reload() async {
        loading = true
        errorMessage = nil
        defer { loading = false }
        do {
            let fetched = try await EvalSampleService.shared.fetchAdminQuotaConfig()
            config = fetched
            allocationMode = fetched.allocationMode
            globalQuotaText = "\(fetched.globalQuota)"
            l1QuotaText = "\(fetched.tierQuotas["L1"] ?? 50)"
            l2QuotaText = "\(fetched.tierQuotas["L2"] ?? 150)"
            l3QuotaText = "\(fetched.tierQuotas["L3"] ?? 300)"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func saveGlobalPolicy() async {
        saving = true
        infoMessage = nil
        errorMessage = nil
        defer { saving = false }
        let g = max(1, min(10000, Int(globalQuotaText.trimmingCharacters(in: .whitespaces)) ?? 200))
        let l1 = max(1, min(10000, Int(l1QuotaText.trimmingCharacters(in: .whitespaces)) ?? 50))
        let l2 = max(1, min(10000, Int(l2QuotaText.trimmingCharacters(in: .whitespaces)) ?? 150))
        let l3 = max(1, min(10000, Int(l3QuotaText.trimmingCharacters(in: .whitespaces)) ?? 300))
        do {
            config = try await EvalSampleService.shared.updateAdminQuotaConfig(
                mode: allocationMode,
                globalQuota: g,
                tierQuotas: ["L1": l1, "L2": l2, "L3": l3]
            )
            await EvalSampleService.shared.refreshInviteStatus()
            infoMessage = allocationMode == "global"
                ? "已更新全员统一月配额为 \(g) 条/月并同步生效。"
                : "已更新分级月配额（L1:\(l1) / L2:\(l2) / L3:\(l3)）并同步生效。"
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
