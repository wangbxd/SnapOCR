import SwiftUI
import Photos
import ImageIO
import Combine

private struct PhotoRound {
    let scene: EvalSceneTag
    var step: EvalSessionStep
    let area: CGRect?

    init(tool: PhotoTool, number: Int, config: AIProviderConfig? = nil, instruction: String = "",
         notice: String = "", area: CGRect? = nil) {
        switch tool {
        case .remove: scene = .photoRemove
        case .replace: scene = .photoReplace
        case .background: scene = .photoBackground
        case .global: scene = .photoGlobal
        default: scene = .photoLocal
        }
        step = EvalSessionStep(step: number, operation: tool.rawValue, provider: config?.provider.rawValue ?? "local",
                               model: config?.imageEditModel ?? "", instruction: instruction, notice: notice)
        self.area = area
    }
}

private struct PhotoContribution: Identifiable {
    let id = UUID()
    let before: UIImage
    let previousBefore: UIImage?
    let after: UIImage
    let round: PhotoRound
    let history: [EvalSessionStep]
}

private final class PhotoVersions: ObservableObject {
    private let directory = PhotoStudioView.historyRoot.appendingPathComponent(UUID().uuidString)
    private(set) var files: [URL] = []
    private(set) var rounds: [PhotoRound?] = []
    var history: [EvalSessionStep] { rounds.prefix(index+1).compactMap { $0?.step } }
    var number: Int { (history.last?.step ?? 0) + 1 }

    func thumbnail(at position: Int) -> UIImage? {
        guard files.indices.contains(position),
              let source = CGImageSourceCreateWithURL(files[position] as CFURL, nil),
              let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 360
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: preview)
    }

    func image(at position: Int) -> UIImage? {
        guard files.indices.contains(position) else { return nil }
        return UIImage(contentsOfFile: files[position].path)
    }
    @Published var index = -1
    var canRedo: Bool { index + 1 < files.count }

    @MainActor func append(_ image: UIImage, round: PhotoRound?) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(UUID().uuidString + ".png")
        try await Task.detached(priority: .userInitiated) {
            guard let data = image.pngData() else { throw PhotoEditAgent.Failure("图片编码失败") }
            try data.write(to: url, options: [.atomic, .completeFileProtection])
        }.value
        while files.count > index + 1 {
            try? FileManager.default.removeItem(at: files.removeLast())
            rounds.removeLast()
        }
        files.append(url)
        rounds.append(round)
        if files.count > 13 {
            try? FileManager.default.removeItem(at: files.remove(at: 1))
            rounds.remove(at: 1)
        }
        index = files.count - 1
    }

    func move(_ delta: Int) -> UIImage? {
        let next = index + delta
        guard files.indices.contains(next), let image = UIImage(contentsOfFile: files[next].path) else { return nil }
        index = next
        return image
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

struct PhotoStudioView: View {
    nonisolated static let historyRoot = FileManager.default.temporaryDirectory.appendingPathComponent("SnapOCRPhotoVersions")
    @ObservedObject var store: AIProviderStore
    var initial: UIImage? = nil
    @StateObject private var versions = PhotoVersions()
    @Environment(\.dismiss) private var dismiss
    @State private var source: UIImage?
    @State private var picked: UIImage?
    @State private var writing = false
    @State private var generated = false
    @State private var candidate: UIImage?
    @State private var camera = false
    @State private var gallery = false
    @State private var settings = false
    @State private var crop = false
    @State private var confirmExit = false
    @State private var tool = PhotoTool.heal
    @State private var sample: CGPoint?
    @State private var ink = Color.red
    @State private var block = 28.0
    @State private var position = CGPoint(x: 0.5, y: 0.5)
    @State private var sizeFactor = 0.08
    @State private var ratio = 1.0
    @State private var painting = false
    @State private var eraseProposal: (original: PhotoStroke, suggested: PhotoStroke, mask: UIImage)?
    @State private var historyUsesNextInstruction = false
    @State private var exportOptions = false
    @State private var brightness = 0.0
    @State private var contrast = 1.0
    @State private var saturation = 1.0
    @State private var strokes: [PhotoStroke] = []
    @State private var selection: PhotoSelection?
    @State private var maskJob: Task<Void, Never>?
    @State private var width = 0.06
    @State private var pen = 0
    @State private var detail = ""
    @State private var nextInstruction = ""
    @State private var model = ""
    @State private var suggestions: [String] = []
    @State private var notice = ""
    @State private var warning = ""
    @State private var job: Task<Void, Never>?
    @State private var jobTitle = "正在使用 AI 处理图片…"
    @State private var requestID = UUID()
    @State private var showChatHistory = false
    @ObservedObject private var eval = EvalSampleService.shared
    @State private var pendingRound: PhotoRound?
    @State private var contribution: PhotoContribution?
    @State private var showVersions = false
    @State private var showParticipation = false
    @State private var compare = false
    @State private var protect = true
    @FocusState private var typing: Bool

    private var dirty: Bool { (tool == .caption && !detail.isEmpty) || brightness != 0 || contrast != 1 || saturation != 1 }
    private var models: [String] {
        PhotoEditAgent.maskModels(store.selectedProvider, configuredModel: store.activeConfig.imageEditModel)
    }
    private var config: AIProviderConfig {
        var value = store.activeConfig
        if tool.usesMask {
            value.imageEditModel = models.contains(model) ? model : (models.first ?? value.imageEditModel)
        }
        return value
    }

    private func shortProviderName(_ kind: AIProviderKind) -> String {
        switch kind {
        case .deepSeek: return "DeepSeek"
        case .doubao: return "豆包"
        case .openAI: return "OpenAI"
        case .wanx: return "通义万相"
        case .custom: return "自定义"
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            if let source {
                canvas(source)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black).clipped()
                controls(source)
            } else {
                ContentUnavailableView("图片编辑", systemImage: "photo.artframe",
                                       description: Text("调色、消除杂物或替换背景"))
                HStack {
                    Button("拍照") { camera = true }.disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))
                    Button("相册选图") { gallery = true }
                }.buttonStyle(.borderedProminent)
                recent
                Spacer()
            }
        }
        .preferredColorScheme(source == nil ? nil : .dark)
        .tint(.mint)
        .disabled(writing || painting)
        .confirmationDialog("导出副本", isPresented: $exportOptions, titleVisibility: .visible) {
            if let source {
                Button("当前尺寸 · \(Int(source.size.width)) × \(Int(source.size.height))") { save(source) }
                if max(source.size.width, source.size.height) > 1080 {
                    Button("轻量 · 长边 1080") {
                        let factor = 1080 / max(source.size.width, source.size.height)
                        let size = CGSize(width: max(1, floor(source.size.width*factor)), height: max(1, floor(source.size.height*factor)))
                        save(PhotoSelection.render(size) { _ in source.draw(in: CGRect(origin: .zero, size: size)) })
                    }
                }
            }
        }
        .overlay { if writing || painting { ProgressView().padding().background(.regularMaterial, in: Circle()) } }
        .navigationTitle(source == nil ? "图片编辑" : "").navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .task { await eval.refreshInviteStatus() }
        .sheet(isPresented: $showVersions) { versionGallery }
        .sheet(isPresented: $showChatHistory) { historySheet }
        .sheet(isPresented: $showParticipation) {
            NavigationStack {
                MyContributionsView()
                    .toolbar { Button("完成") { showParticipation = false } }
            }
        }
        .sheet(item: $contribution) { sample in
            EvalContributionSheet(sourceCrop: sample.before, previousCrop: sample.previousBefore, resultCrop: sample.after,
                originalText: "", targetText: "", engineUsed: sample.round.scene == .photoLocal ? "local" : "ai",
                provider: sample.round.step.provider, model: sample.round.step.model,
                defaultScene: sample.round.scene, sessionHistory: sample.history)
        }
        .navigationBarBackButtonHidden(source != nil)
        .toolbar { toolbar }
        .onAppear { if source == nil, let initial { load(initial) } }
        .onDisappear { cancel() }
        .fullScreenCover(isPresented: $camera) { ImagePicker(sourceType: .camera, selectedImage: $picked) }
        .sheet(isPresented: $gallery) { ImagePicker(sourceType: .photoLibrary, selectedImage: $picked) }
        .onChange(of: picked) { _, image in if let image { load(image); picked = nil } }
        .sheet(isPresented: $settings) { AICenterView(store: store, showDoneButton: true) }
        .fullScreenCover(isPresented: $crop) {
            if let source { ImageCropView(sourceImage: source) { candidate = $0 } }
        }
        .alert("图片编辑", isPresented: Binding(get: { !notice.isEmpty }, set: { if !$0 { notice = "" } })) {
            Button("好") { notice = "" }
        } message: { Text(notice) }
        .confirmationDialog("退出后将清除本次编辑历史", isPresented: $confirmExit, titleVisibility: .visible) {
            Button("退出", role: .destructive) { cancel(); dismiss() }
        }

    }

    private var scopeText: String {
        if !tool.usesMask { return "将发送整张图片" }
        return selection?.area.size == source?.size ? "将发送整图和蒙版" : "将发送选区、周边画面和蒙版"
    }

    private var versionGallery: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 128))], spacing: 16) {
                    ForEach(versions.files.indices, id: \.self) { i in
                        Button {
                            restore(i-versions.index)
                            showVersions = false
                        } label: {
                            VStack {
                                if let image = versions.thumbnail(at: i) {
                                    Image(uiImage: image).resizable().scaledToFit().frame(height: 128)
                                }
                                let step = versions.rounds[i]?.step
                                Text(step.map { "第 \($0.step) 轮 · \($0.operation)" } ?? "原图").font(.caption)
                                Text(i == versions.index ? "当前版本" : "从这里继续").font(.caption2)
                            }.padding(8).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                        }
                    }
                }.padding()
                Text("保留原图与最近 12 轮。回到早期版本后应用新修改，会替换后续版本。").font(.footnote).padding()
                if let source {
                    Button("保存当前图到本机作品") {
                        HistoryStore.shared.save(
                            image: source,
                            recognizedText: "",
                            editedCount: versions.index,
                            revisions: buildHistoryRevisions()
                        )
                        showVersions = false
                    }
                }
            }.navigationTitle("本次修改画廊").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("关闭") { showVersions = false } }
        }
    }

    private var canShareRound: Bool {
        guard eval.inviteStatus.invited, eval.inviteStatus.remainingQuota > 0 else { return false }
        if candidate != nil { return pendingRound != nil }
        return versions.index > 1 || (versions.index == 1 && versions.history.last?.step == 1)
    }

    @ViewBuilder private var participationAction: some View {
        if canShareRound {
            Button("贡献本轮脱敏案例") { shareRound() }
        } else if AuthManager.shared.currentUser != nil {
            Button(eval.inviteStatus.invited ? "查看贡献配额与记录" : "申请贡献资格或查看进度") {
                showParticipation = true
            }
        }
    }

    private func shareRound() {
        guard let source, canShareRound else { return }
        let pending = candidate != nil
        guard let round = pending ? pendingRound : versions.rounds[versions.index],
              let prevImage = pending ? source : versions.image(at: versions.index-1) else { return }
        let original = versions.image(at: 0) ?? prevImage
        let initialImage = original.size == prevImage.size ? original : prevImage
        let hasMultipleRounds = pending ? versions.index > 0 : versions.index > 1
        let after = candidate ?? source
        func cropped(_ image: UIImage) -> UIImage {
            guard let area = round.area, let crop = image.cgImage?.cropping(to: area) else { return image }
            return UIImage(cgImage: crop)
        }
        let steps = versions.history + (pending ? [round.step] : [])
        contribution = PhotoContribution(
            before: cropped(initialImage),
            previousBefore: hasMultipleRounds ? cropped(prevImage) : nil,
            after: cropped(after),
            round: round,
            history: Array(steps.suffix(12))
        )
    }

    private var recent: some View {
        VStack {
        Text("本机作品画廊").font(.headline)
        ScrollView(.horizontal) {
            LazyHStack {
                ForEach(HistoryStore.shared.localWorks(for: AuthManager.shared.currentUser?.id)) { record in
                    if let image = HistoryStore.shared.loadImage(for: record) {
                        Button { load(image) } label: {
                            Image(uiImage: image).resizable().scaledToFill().frame(width: 74, height: 74).clipped()
                        }
                    }
                }
            }
        }.frame(height: 80).padding()
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if let source {
            ToolbarItem(placement: .topBarLeading) {
                Button("退出") { confirmExit = true }.disabled(writing || painting)
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { restore(-1) } label: { Image(systemName: "arrow.uturn.backward") }
                    .disabled(versions.index < 1 || busy)
                Button { restore(1) } label: { Image(systemName: "arrow.uturn.forward") }
                    .disabled(!versions.canRedo || busy)
                Button { showVersions = true } label: { Image(systemName: "photo.stack") }
                    .accessibilityLabel("修改画廊").disabled(busy)
                Menu {
                    participationAction
                    Button("裁剪与旋转") { crop = true }
                    NavigationLink("原位改字") {
                        OCRWorkspaceView(initialMode: .imageEdit, aiStore: store, historyStore: .shared,
                                         preloadImage: source, returnPhoto: { candidate = $0 })
                    }
                    Button("AI 配置") { settings = true }
                } label: { Image(systemName: "ellipsis.circle") }.disabled(busy)
                Button("导出") { exportOptions = true }.buttonStyle(.borderedProminent).disabled(busy)
            }
        }
        ToolbarItemGroup(placement: .keyboard) {
            Spacer()
            Button("完成") { typing = false }
        }
    }

    private var busy: Bool { tool == .frame || writing || painting || job != nil || candidate != nil || dirty || eraseProposal != nil }

    @ViewBuilder private func canvas(_ image: UIImage) -> some View {
        if let candidate {
            CompareSliderView(originalImage: image, editedImage: candidate)
        } else if tool == .caption || tool == .frame {
            GeometryReader { geo in
                let preview = decorated(image, preview: true)
                let scale = min(geo.size.width/preview.size.width, geo.size.height/preview.size.height)
                let w = preview.size.width*scale, h = preview.size.height*scale
                Image(uiImage: preview).resizable().scaledToFit()
                    .frame(width: w, height: h).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                        if tool == .caption && w > 0 && h > 0 {
                            position = CGPoint(x: min(1,max(0,value.location.x/w)), y: min(1,max(0,value.location.y/h)))
                        }
                    })
                    .position(x: geo.size.width/2, y: geo.size.height/2)
            }
        } else if tool.localBrush {
            BrushCanvas(image: image, tint: eraseProposal?.mask, pen: 0, width: width, sample: sample,
                        traceColor: tool == .ink ? UIColor(ink) : .systemMint) { stroke in
                if tool == .clone && sample == nil { sample = stroke.points.first; return }
                guard !busy, eraseProposal == nil else { return }
                paint(image, stroke: stroke, suggest: tool == .heal)
            }.allowsHitTesting(eraseProposal == nil)
        } else if tool.usesMask {
            BrushCanvas(image: image, tint: selection?.tint, pen: pen, width: width) { stroke in
                strokes.append(stroke)
                updateSelection()
            }.allowsHitTesting(job == nil)
        } else {
            Image(uiImage: image).resizable().scaledToFit()
                .brightness(compare ? 0 : brightness).contrast(compare ? 1 : contrast)
                .saturation(compare ? 1 : saturation)
                .onLongPressGesture(minimumDuration: 0.1, pressing: { compare = $0 }, perform: {})
        }
    }

    private var conversationSteps: [EvalSessionStep] {
        let base = versions.history
        if let pending = pendingRound?.step {
            return base + [pending]
        }
        return base
    }

    private func paint(_ image: UIImage, stroke: PhotoStroke, original: PhotoStroke? = nil,
                       suggest: Bool = false) {
        let activeTool = tool
        painting = true
        Task { @MainActor in
            defer { painting = false }
            do {
                if suggest, let proposed = try? await PhotoEditAgent.suggestedEraseStroke(image, line: stroke),
                   source === image, tool == activeTool {
                    let mask = PhotoSelection(size: image.size, strokes: [proposed], inverse: false).tint
                    eraseProposal = (stroke, proposed, mask)
                    return
                }
                let result = try await PhotoEditAgent.paint(image, tool: activeTool, line: stroke,
                    anchor: sample, color: UIColor(ink), block: Int(block))
                guard source === image, tool == activeTool else { return }
                var round = PhotoRound(tool: activeTool, number: versions.number)
                round.step.editSelection = EvalSelectionGrid(mask: result.mask)
                if let original {
                    let mask = PhotoSelection(size: image.size, strokes: [original], inverse: false).tint
                    round.step.brushSelection = EvalSelectionGrid(mask: mask)
                }
                commit(result.image, localRound: round)
            } catch { notice = error.localizedDescription }
        }
    }

    private func aiHistoryPanel(useNextInstruction: Bool = false) -> some View {
        Button {
            historyUsesNextInstruction = useNextInstruction
            showChatHistory = true
        } label: {
            Label("AI 对话历史（共 \(conversationSteps.count) 轮）", systemImage: "bubble.left.and.bubble.right")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.bordered)
        .disabled(conversationSteps.isEmpty)
    }

    private var historySheet: some View {
        NavigationStack {
            List(conversationSteps.reversed()) { step in
                VStack(alignment: .leading, spacing: 6) {
                    Text("第 \(step.step) 轮 · \(step.operation)").font(.headline)
                    Text(pendingRound?.step.id == step.id ? "待确认" : "已应用")
                        .font(.caption).foregroundStyle(.secondary)
                    if !step.model.isEmpty { Text(step.model).font(.caption).textSelection(.enabled) }
                    if !step.instruction.isEmpty {
                        Text(step.instruction).textSelection(.enabled)
                        Button("使用这条指令") {
                            if historyUsesNextInstruction { nextInstruction = step.instruction }
                            else { detail = step.instruction }
                            showChatHistory = false
                        }.buttonStyle(.borderless)
                    } else {
                        Text(step.provider == "local" ? "本地操作" : "未填写补充要求")
                            .foregroundStyle(.secondary)
                    }
                    if !step.notice.isEmpty { Text(step.notice).font(.caption).foregroundStyle(Color.orange) }
                }
                .padding(.vertical, 3)
            }
            .navigationTitle("AI 对话历史")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { showChatHistory = false } }
        }
    }

    @ViewBuilder private func controls(_ image: UIImage) -> some View {
        if job != nil {
            AIProgressBarView(
                title: jobTitle,
                estimatedSeconds: 18,
                darkSurface: true,
                onCancel: { cancel() }
            )
            .padding(.horizontal)
            .padding(.vertical, 6)
        } else if let candidate {
            Text(warning.isEmpty ? "拖动分隔线核对结果" : warning).font(.caption)
            if generated {
                aiHistoryPanel(useNextInstruction: tool == .global)
            }
            if generated && tool == .global {
                HStack {
                    TextField("在这张结果上继续修改…", text: $nextInstruction)
                        .textFieldStyle(.roundedBorder).focused($typing)
                    Button("继续生成") {
                        typing = false
                        commit(candidate, followUp: nextInstruction)
                    }.disabled(nextInstruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.padding(.horizontal)
            }
            HStack {
                Button("放弃") { nextInstruction = ""; self.candidate = nil; pendingRound = nil; generated = false; warning = "" }
                if generated { Button("重试原指令") { ask(false) } }
                Button(generated && tool != .global ? "应用并继续改" : "应用") { commit(candidate) }.buttonStyle(.borderedProminent)
            }
            if generated {
                Text("\(config.provider.displayName) · \(scopeText) · 每次生成可能计费").font(.caption2)
                HStack {
                    Button("应用并查看画廊") { commit(candidate, openGallery: true) }
                    participationAction
                }.font(.footnote)
            }
        } else {
            VStack(spacing: 8) {
                if let proposal = eraseProposal {
                    Text("要消除高亮的整个区域吗？").font(.subheadline)
                    HStack {
                        Button("取消") { eraseProposal = nil }
                        Button("只按笔迹") {
                            eraseProposal = nil
                            paint(image, stroke: proposal.original)
                        }
                        Button("消除高亮区域") {
                            eraseProposal = nil
                            paint(image, stroke: proposal.suggested, original: proposal.original)
                        }.buttonStyle(.borderedProminent)
                    }
                } else if tool.localBrush {
                    brushControls
                } else if tool == .caption || tool == .frame {
                    decorationControls(image)
                } else if tool == .filters {
                    filterControls(image)
                } else if tool == .adjust {
                    adjustment("亮度", $brightness, -0.5...0.5)
                    adjustment("对比度", $contrast, 0...2)
                    adjustment("饱和度", $saturation, 0...2)
                    HStack {
                        Button("裁剪与旋转") { crop = true }.disabled(dirty)
                        Button("重置") { reset() }
                        Button("应用") {
                            commit(PhotoEditAgent.adjusted(image, brightness: brightness, contrast: contrast, saturation: saturation))
                        }.disabled(!dirty).buttonStyle(.borderedProminent)
                    }
                } else {
                    aiControls
                }
                if !typing && eraseProposal == nil {
                    if tool.eraserGroup { toolStrip([.heal, .remove, .text, .clone], categories: false) }
                    Divider()
                    toolStrip([.heal, .caption, .filters, .ink, .mosaic, .frame, .adjust, .replace, .background, .global], categories: true)
                }
            }.padding(.horizontal).padding(.bottom, 6)
                .onChange(of: tool) { _, _ in reset(); sample = nil; position = CGPoint(x: 0.5, y: 0.5) }
        }
    }

    private func decorated(_ image: UIImage, preview: Bool) -> UIImage {
        PhotoEditAgent.decorate(image, frame: tool == .frame, color: UIColor(ink), text: detail,
                                position: position, amount: sizeFactor, ratio: ratio, preview: preview)
    }

    private func decorationControls(_ image: UIImage) -> some View {
        VStack(spacing: 6) {
            if tool == .caption {
                TextField("输入文字，在图上拖动定位", text: $detail).textFieldStyle(.roundedBorder).focused($typing)
            } else {
                Picker("比例", selection: $ratio) {
                    Text("方形").tag(1.0)
                    Text("3:4").tag(0.75)
                    Text("9:16").tag(9.0/16)
                    Text("16:9").tag(16.0/9)
                }.pickerStyle(.segmented)
            }
            HStack {
                ColorPicker("颜色", selection: $ink, supportsOpacity: false).labelsHidden()
                Text(tool == .caption ? "字号" : "留白").font(.caption)
                Slider(value: $sizeFactor, in: 0.02...0.32)
                if tool == .caption { Button("清空") { detail = "" } }
                Button("应用") {
                    typing = false
                    commit(decorated(image, preview: false))
                }.disabled(tool == .caption && detail.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if tool == .caption && !typing {
                NavigationLink("识别并修改原图文字") {
                    OCRWorkspaceView(initialMode: .imageEdit, aiStore: store, historyStore: .shared,
                                     preloadImage: image, returnPhoto: { candidate = $0 })
                }.disabled(dirty)
            }
        }
    }

    private func filterControls(_ image: UIImage) -> some View {
        VStack {
            HStack {
                Button("原图") { reset() }
                Button("黑白") { brightness = 0; contrast = 1.2; saturation = 0 }
                Button("鲜明") { brightness = 0.03; contrast = 1.15; saturation = 1.5 }
                Button("柔光") { brightness = 0.09; contrast = 0.85; saturation = 0.8 }
                Button("应用") {
                    commit(PhotoEditAgent.adjusted(image, brightness: brightness, contrast: contrast, saturation: saturation))
                }.disabled(!dirty).buttonStyle(.borderedProminent)
            }
            adjustment("饱和度", $saturation, 0...2)
        }
    }

    private func toolStrip(_ tools: [PhotoTool], categories: Bool) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(tools, id: \.self) { item in
                    let group = categories && item == .heal
                    let selected = group ? tool.eraserGroup : tool == item
                    Button {
                        if !selected { tool = item }
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: item.symbol).font(categories ? .body : .title3)
                            Text(group ? "消除" : item.rawValue).font(.subheadline.weight(selected ? .bold : .regular))
                            if categories { Capsule().fill(selected ? Color.mint : Color.clear).frame(width: 22, height: 3) }
                        }.frame(minWidth: categories ? 54 : 73, minHeight: 44)
                            .foregroundStyle(selected ? Color.mint : Color.white)
                    }
                }
            }
        }.disabled(dirty)
    }

    private var brushControls: some View {
        VStack(spacing: 4) {
            if tool == .heal {
                Text("涂抹消除 · 双指缩放移动").font(.footnote)
            }
            if tool == .text {
                Text("轻点一行文字，用周围背景覆盖整行").font(.footnote)
            } else {
                if tool == .clone {
                    HStack {
                        Text(sample == nil ? "先轻点取样，再涂抹到目标位置" : "从圆点取样，涂抹到目标位置")
                        Button("重新取样") { sample = nil }
                    }.font(.footnote)
                }
                HStack {
                    if tool == .ink { ColorPicker("颜色", selection: $ink, supportsOpacity: false).labelsHidden() }
                    Text("笔径").font(.caption)
                    Slider(value: $width, in: 0.005...0.35)
                    Text("\(Int(width*1000))‰").font(.caption.monospacedDigit())
                }
                if tool == .mosaic {
                    HStack {
                        Text("色块").font(.caption)
                        Slider(value: $block, in: 6...96, step: 2)
                        Text("\(Int(block)) px").font(.caption.monospacedDigit())
                    }
                }
            }
        }
    }

    private func adjustment(_ name: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        HStack {
            Text(name).font(.caption).frame(width: 46)
            Slider(value: value, in: range)
            Text(value.wrappedValue, format: .number.precision(.fractionLength(2))).font(.caption.monospacedDigit())
        }
    }

    private var aiControls: some View {
        VStack(spacing: 6) {
            HStack {
                Text("\(config.provider.displayName) · \(scopeText) · 可能计费").lineLimit(2)
                Spacer()
                if canShareRound { Button("贡献本轮") { shareRound() } }
            }.font(.caption).foregroundStyle(Color.secondary)
            if versions.index > 0 && !typing {
                Button("第 \(versions.number) 轮 · 查看修改画廊") { showVersions = true }
                    .font(.caption)
                aiHistoryPanel()
            }
            if tool.usesMask && !typing {
                Text(tool == .background ? "涂出要保留的主体，粉色背景将替换" : "涂选要修改的位置，双指缩放移动")
                    .font(.caption)
                HStack {
                    Picker("画笔", selection: $pen) {
                        Text("画笔").tag(0)
                        Text("橡皮").tag(1)
                        Text("套索").tag(2)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: pen) { _, newValue in
                        if newValue == 1 && strokes.isEmpty {
                            pen = 0
                            notice = "请先用画笔或套索涂选区域，再使用橡皮擦除选区"
                        }
                    }
                    Button("退一笔") {
                        if !strokes.isEmpty { strokes.removeLast() }
                        if strokes.isEmpty && pen == 1 { pen = 0 }
                        updateSelection()
                    }.disabled(strokes.isEmpty)
                    Button("清空") {
                        strokes = []
                        if pen == 1 { pen = 0 }
                        updateSelection()
                    }
                }
                if pen != 2 { Slider(value: $width, in: 0.005...0.35) }
            }
            HStack {
                TextField(tool == .remove ? "补充要求（选填）" : (versions.index > 0 ? "基于当前图继续修改…" : "描述想要的效果"), text: $detail)
                    .textFieldStyle(.roundedBorder).focused($typing)
                if tool == .global {
                    Menu("建议") {
                        Button("发送整图获取建议 · 可能计费") { ask(true) }
                        ForEach(suggestions, id: \.self) { item in Button(item) { detail = item } }
                    }
                }
            }
            HStack {
                Menu {
                    Section("切换服务商") {
                        ForEach(AIProviderKind.allCases.filter { $0.supportsImageEditing }) { provider in
                            Button {
                                store.selectedProvider = provider
                                model = ""
                            } label: {
                                if store.selectedProvider == provider {
                                    Label(provider.displayName, systemImage: "checkmark")
                                } else {
                                    Text(provider.displayName)
                                }
                            }
                        }
                    }
                    if !models.isEmpty {
                        Section("修图模型（\(shortProviderName(store.selectedProvider))）") {
                            ForEach(models, id: \.self) { item in
                                Button {
                                    model = item
                                    if !tool.usesMask {
                                        var updated = store.activeConfig
                                        updated.imageEditModel = item
                                        store.updateConfig(updated)
                                    }
                                } label: {
                                    if config.imageEditModel == item {
                                        Label(item, systemImage: "checkmark")
                                    } else {
                                        Text(item)
                                    }
                                }
                            }
                        }
                    }
                    Divider()
                    Button {
                        settings = true
                    } label: {
                        Label("AI 中心配置", systemImage: "sparkles")
                    }
                } label: {
                    let activeModel = config.imageEditModel.isEmpty ? "选择模型" : config.imageEditModel
                    Text("\(shortProviderName(config.provider)) · \(activeModel)").lineLimit(1)
                }
                Toggle("护字", isOn: $protect).fixedSize()
                Button("生成预览") { ask(false) }.buttonStyle(.borderedProminent).disabled(maskJob != nil)
            }.font(.footnote)
        }
    }

    private func updateSelection() {
        guard let source else { return }
        maskJob?.cancel()
        selection = nil
        guard !strokes.isEmpty else { maskJob = nil; return }
        let size = source.size, lines = strokes, inverse = tool == .background
        maskJob = Task { @MainActor in
            let rendered = await Task.detached(priority: .userInitiated) {
                PhotoSelection(size: size, strokes: lines, inverse: inverse)
            }.value
            guard !Task.isCancelled else { return }
            selection = rendered
            maskJob = nil
        }
    }

    private func ask(_ advice: Bool) {
        typing = false
        guard config.provider.supportsImageEditing, !config.imageEditModel.isEmpty else {
            notice = "请先选择支持修图的服务商和模型（支持豆包、通义万相、OpenAI 及自定义兼容接口）"
            return
        }
        guard !store.apiKey(for: config.provider).isEmpty else { settings = true; return }
        if tool.usesMask && selection?.valid != true { notice = "请先涂选部分画面"; return }
        if !advice && tool != .remove && detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            notice = "请填写修改要求"; return
        }
        if !advice && tool == .global && ["只改这里", "只修改这里", "只改选区"].contains(where: { detail.contains($0) }) {
            notice = "请切换到消除或替换，涂选想改的位置"
            return
        }
        run(suggest: advice)
    }

    private func run(suggest: Bool) {
        guard let source, job == nil else { return }
        let id = UUID(), chosen = config, key = store.apiKey(for: chosen.provider)
        let currentTool = tool
        let mask = selection
        let checkText = protect
        let instruction = detail
        requestID = id
        jobTitle = suggest
            ? "正在使用 \(chosen.provider.displayName) 分析图片并生成建议…"
            : "正在使用 \(chosen.provider.displayName)（\(chosen.imageEditModel)）执行\(currentTool.rawValue)…"
        job = Task { @MainActor in
            defer { if id == requestID { job = nil } }
            do {
                if suggest {
                    let items = try await AIServiceClient.suggestImageEdits(image: source, config: chosen, apiKey: key)
                    guard id == requestID else { return }
                    suggestions = items
                    detail = items.first ?? detail
                    if items.isEmpty { notice = "没有可用建议" }
                    return
                }
                let round = PhotoRound(tool: currentTool, number: versions.number, config: chosen)
                let policy = AgentPolicyStore.shared.policy(for: round.scene)
                let memories = await AgentPolicyStore.shared.retrieveMemories(for: round.scene, userInstruction: instruction)
                let basePrompt = policy.promptTemplate + "\n用户本轮要求：" + instruction + (checkText ? "。保留非目标区域的文字、字形和标识。" : "")
                let prompt = AgentPolicyStore.composePromptWithMemories(
                    basePrompt: basePrompt,
                    userInstruction: instruction,
                    memories: memories
                )
                let output = try await PhotoEditAgent.edit(source, tool: currentTool, selection: mask,
                                                           detail: prompt, config: chosen, key: key)
                guard id == requestID else { return }
                var check = ""
                if checkText {
                    let before = try? await TextRecognizer.recognize(from: source, forVerification: true)
                    try Task.checkCancellation()
                    let after = try? await TextRecognizer.recognize(from: output, forVerification: true)
                    if let before, let after, !before.fullText.isEmpty {
                        if before.fullText != after.fullText { check = "检测到文字差异，请对比确认" }
                    } else { check = "无法核对文字，请检查预览" }
                }
                guard id == requestID else { return }
                nextInstruction = ""
                pendingRound = PhotoRound(tool: currentTool, number: versions.number, config: chosen,
                                          instruction: instruction, notice: check, area: mask?.area)
                if let mask {
                    pendingRound?.step.editSelection = EvalSelectionGrid(mask: mask.tint, crop: mask.area)
                }
                generated = true
                warning = check
                candidate = output
            } catch {
                if id == requestID { notice = error.localizedDescription }
            }
        }
    }

    private func cancel() {
        requestID = UUID()
        job?.cancel()
        job = nil
    }

    private func load(_ image: UIImage) {
        let upright = image.normalizedUpImage()
        guard let cg = upright.cgImage else { notice = "图片读取失败"; return }
        let photo = UIImage(cgImage: cg)
        let factor = min(1, 2400 / max(photo.size.width, photo.size.height))
        let size = CGSize(width: max(1, floor(photo.size.width*factor)), height: max(1, floor(photo.size.height*factor)))
        commit(PhotoSelection.render(size) { _ in photo.draw(in: CGRect(origin: .zero, size: size)) })
    }

    private func commit(_ image: UIImage, followUp: String? = nil, openGallery: Bool = false, localRound: PhotoRound? = nil) {
        guard !writing else { return }
        writing = true
        Task { @MainActor in
            defer { writing = false }
            do {
                let local = PhotoRound(tool: tool.localBrush || tool == .caption || tool == .filters || tool == .frame ? tool : .adjust,
                                       number: versions.number)
                let round = source == nil ? nil : (pendingRound ?? localRound ?? local)
                try await versions.append(image, round: round)
                source = image
                if tool == .frame { tool = .adjust }
                reset()
                if openGallery { showVersions = true }
                if let followUp {
                    detail = followUp
                    ask(false)
                }
            } catch { notice = error.localizedDescription }
        }
    }

    private func restore(_ delta: Int) {
        guard let image = versions.move(delta) else { notice = "无法读取此版本"; return }
        source = image
        reset()
    }

    private func reset() {
        brightness = 0
        contrast = 1
        saturation = 1
        maskJob?.cancel()
        maskJob = nil
        strokes = []
        selection = nil
        eraseProposal = nil
        candidate = nil
        pendingRound = nil
        generated = false
        detail = ""
        nextInstruction = ""
        suggestions = []
        warning = ""
        pen = 0
    }

    private func buildHistoryRevisions() -> [HistoryRevisionInput] {
        var result: [HistoryRevisionInput] = []
        for idx in versions.files.indices {
            guard let img = versions.image(at: idx) else { continue }
            if idx == 0 {
                result.append(HistoryRevisionInput(
                    step: 0, title: "初始原图", instruction: "", provider: "", model: "", image: img
                ))
            } else if let step = versions.rounds[idx]?.step {
                result.append(HistoryRevisionInput(
                    step: step.step,
                    title: "第 \(step.step) 轮 · \(step.operation)",
                    instruction: step.instruction,
                    provider: step.provider,
                    model: step.model,
                    image: img
                ))
            }
        }
        return result
    }

    private func save(_ image: UIImage) {
        writing = true
        Task { @MainActor in
            defer { writing = false }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.creationRequestForAsset(from: image)
                }
                HistoryStore.shared.save(
                    image: image,
                    recognizedText: "",
                    editedCount: versions.index,
                    revisions: buildHistoryRevisions()
                )
                notice = "已保存副本到相册"
            } catch { notice = error.localizedDescription }
        }
    }
}

private struct BrushCanvas: UIViewRepresentable {
    let image: UIImage
    let tint: UIImage?
    let pen: Int
    let width: Double
    var sample: CGPoint? = nil
    var traceColor: UIColor = .systemPink
    let finish: (PhotoStroke) -> Void

    func makeUIView(context: Context) -> ZoomBoard { ZoomBoard() }
    func updateUIView(_ view: ZoomBoard, context: Context) { view.input = self }

    final class ZoomBoard: UIScrollView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        private let photo = UIImageView()
        private let overlay = UIImageView()
        private let trace = CAShapeLayer()
        private let marker = CAShapeLayer()
        private var points: [CGPoint] = []
        private var multitouch = false
        var input: BrushCanvas? {
            didSet {
                if photo.image !== input?.image {
                    if photo.image?.size != input?.image.size { zoomScale = 1 }
                    photo.image = input?.image
                    setNeedsLayout()
                }
                overlay.image = input?.tint
                positionMarker()
            }
        }

        init() {
            super.init(frame: .zero)
            delegate = self
            maximumZoomScale = 8
            panGestureRecognizer.minimumNumberOfTouches = 2
            addSubview(photo)
            photo.addSubview(overlay)
            overlay.alpha = 0.48
            photo.layer.addSublayer(trace)
            photo.layer.addSublayer(marker)
            marker.strokeColor = UIColor.white.cgColor
            marker.fillColor = UIColor.systemMint.withAlphaComponent(0.6).cgColor
            marker.lineWidth = 2
            trace.lineCap = .round
            trace.lineJoin = .round
            trace.fillColor = UIColor.clear.cgColor
            let brush = UILongPressGestureRecognizer(target: self, action: #selector(paint(_:)))
            brush.minimumPressDuration = 0
            brush.numberOfTouchesRequired = 1
            brush.delegate = self
            addGestureRecognizer(brush)
        }

        required init?(coder: NSCoder) { return nil }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        private func positionMarker() {
            guard let sample = input?.sample else { marker.path = nil; return }
            marker.path = UIBezierPath(ovalIn: CGRect(x: sample.x*photo.bounds.width-7,
                y: sample.y*photo.bounds.height-7, width: 14, height: 14)).cgPath
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let image = photo.image, zoomScale == 1 else { return }
            let scale = min(bounds.width/image.size.width, bounds.height/image.size.height)
            let size = CGSize(width: image.size.width*scale, height: image.size.height*scale)
            photo.frame = CGRect(x: (bounds.width-size.width)/2, y: (bounds.height-size.height)/2,
                                 width: size.width, height: size.height)
            overlay.frame = photo.bounds
            positionMarker()
            contentSize = bounds.size
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { photo }

        @objc private func paint(_ gesture: UILongPressGestureRecognizer) {
            guard let input, photo.bounds.width > 0 else { return }
            if input.pen == 1 && overlay.image == nil { return }
            if gesture.state == .began { multitouch = false }
            if gesture.numberOfTouches > 1 || isZooming || isDragging { multitouch = true }
            if gesture.state == .cancelled || multitouch {
                trace.path = nil
                points = []
                return
            }
            let point = gesture.location(in: photo)
            if gesture.state == .began {
                points = []
                guard photo.bounds.contains(point) else { return }
            } else if points.isEmpty { return }
            points.append(CGPoint(x: min(1, max(0, point.x/photo.bounds.width)), y: min(1, max(0, point.y/photo.bounds.height))))
            let path = UIBezierPath()
            for (i, p) in points.enumerated() {
                let location = CGPoint(x: p.x*photo.bounds.width, y: p.y*photo.bounds.height)
                if i == 0 { path.move(to: location) } else { path.addLine(to: location) }
            }
            trace.strokeColor = (input.pen == 1 ? UIColor.white : input.traceColor).withAlphaComponent(0.65).cgColor
            trace.lineWidth = input.pen == 2 ? 2 : input.width * min(photo.bounds.width, photo.bounds.height)
            trace.path = path.cgPath
            if gesture.state == .ended {
                input.finish(PhotoStroke(points: points, width: input.width, erase: input.pen == 1, lasso: input.pen == 2))
                trace.path = nil
                points = []
            }
        }
    }
}
