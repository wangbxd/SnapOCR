import SwiftUI
import Photos
import Combine

private final class PhotoVersions: ObservableObject {
    private let directory = PhotoStudioView.historyRoot.appendingPathComponent(UUID().uuidString)
    private var files: [URL] = []
    @Published var index = -1
    var canRedo: Bool { index + 1 < files.count }

    @MainActor func append(_ image: UIImage) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(UUID().uuidString + ".png")
        try await Task.detached(priority: .userInitiated) {
            guard let data = image.pngData() else { throw PhotoEditAgent.Failure("图片编码失败") }
            try data.write(to: url, options: [.atomic, .completeFileProtection])
        }.value
        while files.count > index + 1 { try? FileManager.default.removeItem(at: files.removeLast()) }
        files.append(url)
        if files.count > 7 { try? FileManager.default.removeItem(at: files.remove(at: 1)) }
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
    @State private var tool = PhotoTool.adjust
    @State private var brightness = 0.0
    @State private var contrast = 1.0
    @State private var saturation = 1.0
    @State private var strokes: [PhotoStroke] = []
    @State private var selection: PhotoSelection?
    @State private var maskJob: Task<Void, Never>?
    @State private var width = 0.06
    @State private var pen = 0
    @State private var detail = ""
    @State private var model = ""
    @State private var suggestions: [String] = []
    @State private var notice = ""
    @State private var warning = ""
    @State private var job: Task<Void, Never>?
    @State private var requestID = UUID()
    @State private var asking = false
    @State private var suggest = false
    @State private var compare = false
    @State private var protect = true
    @FocusState private var typing: Bool

    private var dirty: Bool { brightness != 0 || contrast != 1 || saturation != 1 }
    private var models: [String] { PhotoEditAgent.maskModels(store.selectedProvider) }
    private var config: AIProviderConfig {
        var value = store.activeConfig
        if tool.usesMask { value.imageEditModel = models.contains(model) ? model : models.first ?? "" }
        return value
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
        .disabled(writing)
        .overlay { if writing { ProgressView("正在保存编辑步骤…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14)) } }
        .navigationTitle("图片编辑").navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(source != nil)
        .toolbar { toolbar }
        .onAppear { if source == nil, let initial { load(initial) } }
        .onDisappear { cancel() }
        .fullScreenCover(isPresented: $camera) { ImagePicker(sourceType: .camera, selectedImage: $picked) }
        .sheet(isPresented: $gallery) { ImagePicker(sourceType: .photoLibrary, selectedImage: $picked) }
        .onChange(of: picked) { _, image in if let image { load(image); picked = nil } }
        .sheet(isPresented: $settings) { AISettingsView(store: store) }
        .fullScreenCover(isPresented: $crop) {
            if let source { ImageCropView(sourceImage: source) { candidate = $0 } }
        }
        .alert("图片编辑", isPresented: Binding(get: { !notice.isEmpty }, set: { if !$0 { notice = "" } })) {
            Button("好") { notice = "" }
        } message: { Text(notice) }
        .confirmationDialog("退出后将清除本次编辑历史", isPresented: $confirmExit, titleVisibility: .visible) {
            Button("退出", role: .destructive) { cancel(); dismiss() }
        }
        .confirmationDialog("发送至 \(config.provider.displayName) · \(suggest ? config.visionModel : config.imageEditModel)",
                            isPresented: $asking, titleVisibility: .visible) {
            Button("确认发送") { run() }
        } message: {
            Text("\(scopeText)。调用可能计费，取消后服务商仍可能计费。")
        }
    }

    private var scopeText: String {
        if suggest || !tool.usesMask { return "将发送整张图片" }
        return selection?.area.size == source?.size ? "将发送整图和蒙版" : "将发送选区、周边画面和蒙版"
    }

    private var recent: some View {
        ScrollView(.horizontal) {
            HStack {
                ForEach(HistoryStore.shared.localWorks(for: AuthManager.shared.currentUser?.id).prefix(6)) { record in
                    if let image = HistoryStore.shared.loadImage(for: record) {
                        Button { load(image) } label: {
                            Image(uiImage: image).resizable().scaledToFill().frame(width: 74, height: 74).clipped()
                        }
                    }
                }
            }
        }.padding()
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if let source {
            ToolbarItem(placement: .topBarLeading) {
                Button("退出") { confirmExit = true }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { restore(-1) } label: { Image(systemName: "arrow.uturn.backward") }
                    .disabled(versions.index < 1 || busy)
                Button { restore(1) } label: { Image(systemName: "arrow.uturn.forward") }
                    .disabled(!versions.canRedo || busy)
                Menu {
                    Button("裁剪与旋转") { crop = true }
                    NavigationLink("原位改字") {
                        OCRWorkspaceView(initialMode: .imageEdit, aiStore: store, historyStore: .shared,
                                         preloadImage: source, returnPhoto: { candidate = $0 })
                    }
                    Button("AI 配置") { settings = true }
                } label: { Image(systemName: "ellipsis.circle") }.disabled(busy)
                Button("保存") { save(source) }.disabled(busy)
            }
        }
        ToolbarItemGroup(placement: .keyboard) {
            Spacer()
            Button("完成") { typing = false }
        }
    }

    private var busy: Bool { writing || job != nil || candidate != nil || dirty }

    @ViewBuilder private func canvas(_ image: UIImage) -> some View {
        if let candidate {
            CompareSliderView(originalImage: image, editedImage: candidate)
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

    @ViewBuilder private func controls(_ image: UIImage) -> some View {
        if job != nil {
            HStack { ProgressView(); Text("正在处理…"); Button("取消") { cancel() } }.padding()
        } else if let candidate {
            Text(warning.isEmpty ? "拖动分隔线核对结果" : warning).font(.caption)
            HStack {
                Button("放弃") { self.candidate = nil; generated = false; warning = "" }
                if generated { Button("重新生成") { ask(false) } }
                Button("应用") { commit(candidate) }.buttonStyle(.borderedProminent)
            }.padding(.bottom)
        } else {
            VStack(spacing: 8) {
                Picker("工具", selection: $tool) {
                    ForEach(PhotoTool.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).disabled(dirty)
                    .onChange(of: tool) { _, _ in reset() }
                if tool == .adjust {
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
            }.padding(.horizontal).padding(.bottom, 6)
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
            if tool.usesMask && !typing {
                Text(tool == .background ? "涂出要保留的主体，粉色背景将替换" : "涂选要修改的位置，双指缩放移动")
                    .font(.caption)
                HStack {
                    Picker("画笔", selection: $pen) {
                        Text("画笔").tag(0)
                        Text("橡皮").tag(1)
                        Text("套索").tag(2)
                    }.pickerStyle(.segmented)
                    Button("退一笔") { strokes.removeLast(); updateSelection() }.disabled(strokes.isEmpty)
                    Button("清空") { strokes = []; updateSelection() }
                }
                if pen != 2 { Slider(value: $width, in: 0.005...0.35) }
            }
            HStack {
                TextField(tool == .remove ? "补充要求（选填）" : "描述想要的效果", text: $detail)
                    .textFieldStyle(.roundedBorder).focused($typing)
                if tool == .global {
                    Menu("建议") {
                        Button("发送整图获取建议") { ask(true) }
                        ForEach(suggestions, id: \.self) { item in Button(item) { detail = item } }
                    }
                }
            }
            HStack {
                Menu {
                    ForEach(AIProviderKind.allCases.filter { $0.supportsImageEditing }) { provider in
                        Button(provider.displayName) { store.selectedProvider = provider; model = "" }
                    }
                    ForEach(models, id: \.self) { item in Button(item) { model = item } }
                    Button("AI 配置") { settings = true }
                } label: {
                    Text(config.imageEditModel.isEmpty ? "选择蒙版模型" : config.imageEditModel).lineLimit(1)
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
            notice = "局部编辑请选择 OpenAI 或通义万相蒙版模型，整图请选择修图服务商"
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
        suggest = advice
        asking = true
    }

    private func run() {
        guard let source, job == nil else { return }
        let id = UUID(), chosen = config, key = store.apiKey(for: chosen.provider)
        let currentTool = tool
        let mask = selection
        let checkText = protect
        let instruction = detail
        requestID = id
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
                let prompt = instruction + (checkText ? "。保留非目标区域的文字、字形和标识。" : "")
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

    private func commit(_ image: UIImage) {
        guard !writing else { return }
        writing = true
        Task { @MainActor in
            defer { writing = false }
            do {
                try await versions.append(image)
                source = image
                reset()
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
        candidate = nil
        generated = false
        detail = ""
        suggestions = []
        warning = ""
        pen = 0
    }

    private func save(_ image: UIImage) {
        writing = true
        Task { @MainActor in
            defer { writing = false }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.creationRequestForAsset(from: image)
                }
                HistoryStore.shared.save(image: image, recognizedText: "", editedCount: versions.index)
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
    let finish: (PhotoStroke) -> Void

    func makeUIView(context: Context) -> ZoomBoard { ZoomBoard() }
    func updateUIView(_ view: ZoomBoard, context: Context) { view.input = self }

    final class ZoomBoard: UIScrollView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        private let photo = UIImageView()
        private let overlay = UIImageView()
        private let trace = CAShapeLayer()
        private var points: [CGPoint] = []
        private var multitouch = false
        var input: BrushCanvas? {
            didSet {
                if photo.image !== input?.image {
                    zoomScale = 1
                    photo.image = input?.image
                    setNeedsLayout()
                }
                overlay.image = input?.tint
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

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let image = photo.image, zoomScale == 1 else { return }
            let scale = min(bounds.width/image.size.width, bounds.height/image.size.height)
            let size = CGSize(width: image.size.width*scale, height: image.size.height*scale)
            photo.frame = CGRect(x: (bounds.width-size.width)/2, y: (bounds.height-size.height)/2,
                                 width: size.width, height: size.height)
            overlay.frame = photo.bounds
            contentSize = bounds.size
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { photo }

        @objc private func paint(_ gesture: UILongPressGestureRecognizer) {
            guard let input, photo.bounds.width > 0 else { return }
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
            trace.strokeColor = (input.pen == 1 ? UIColor.white : UIColor.systemPink).withAlphaComponent(0.65).cgColor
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
