import AVKit
import SwiftUI
import UIKit

struct APIKeyGuideView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selectedTab: GuideProvider

    // Native MP4 Video Player state (downloads & caches from Supabase public `tutorials/{id}.mp4` or local bundle)
    @State private var avPlayer: AVPlayer?
    @State private var isLoadingVideo: Bool = false
    @State private var videoDownloadStatus: String?
    @State private var videoLoadTask: Task<Void, Never>?

    // Fallback animated walkthrough state when MP4 is not yet uploaded
    @State private var currentStepIndex: Int = 0
    @State private var isPlayingDemo: Bool = true
    @State private var stepProgress: Double = 0.0
    @State private var pulseHighlight: Bool = false
    @State private var playerTask: Task<Void, Never>?

    // External Browser Picker state
    @State private var pendingExternalURL: URL?
    @State private var showBrowserPicker: Bool = false
    @State private var copyToast: String?

    init(initialProvider: AIProviderKind = .doubao) {
        switch initialProvider {
        case .deepSeek:
            _selectedTab = State(initialValue: .deepSeek)
        case .wanx:
            _selectedTab = State(initialValue: .wanx)
        case .doubao:
            _selectedTab = State(initialValue: .doubao)
        case .openAI, .custom:
            _selectedTab = State(initialValue: .openAI)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("平台", selection: $selectedTab) {
                        ForEach(GuideProvider.allCases) { item in
                            Text(item.shortTitle).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: selectedTab) { _, newTab in
                        currentStepIndex = 0
                        stepProgress = 0
                        loadTutorialVideo(for: newTab)
                    }

                    // Top Video Area: Real cached MP4 VideoPlayer (fallback to interactive walkthrough if MP4 not uploaded yet)
                    tutorialVideoSection(for: selectedTab)

                    overviewCard(for: selectedTab)
                    quickLinksCard(for: selectedTab)
                    stepByStepSection(for: selectedTab)
                    tipsCard(for: selectedTab)
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("API Key 图文与视频教程")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .confirmationDialog("选择浏览器打开", isPresented: $showBrowserPicker, titleVisibility: .visible) {
                if let targetURL = pendingExternalURL {
                    ForEach(ExternalBrowserOption.availableOptions(), id: \.id) { browser in
                        Button(browser.title) {
                            browser.open(targetURL)
                        }
                    }
                    Button("复制链接") {
                        UIPasteboard.general.string = targetURL.absoluteString
                        copyToast = "链接已复制到剪贴板"
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                            copyToast = nil
                        }
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                if let targetURL = pendingExternalURL {
                    Text(targetURL.host ?? targetURL.absoluteString)
                }
            }
            .overlay(alignment: .bottom) {
                if let toast = copyToast {
                    Text(toast)
                        .font(.caption)
                        .fontWeight(.medium)
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.8), in: Capsule())
                        .padding(.bottom, 20)
                }
            }
            .onAppear {
                startDemoLoop()
                loadTutorialVideo(for: selectedTab)
            }
            .onDisappear {
                playerTask?.cancel()
                videoLoadTask?.cancel()
                avPlayer?.pause()
                avPlayer = nil
            }
        }
    }

    // MARK: - Top Native MP4 Video Player (with Offline Cache & Walkthrough Fallback)

    @ViewBuilder
    private func tutorialVideoSection(for provider: GuideProvider) -> some View {
        if let player = avPlayer {
            VStack(spacing: 0) {
                VideoPlayer(player: player)
                    .frame(height: 220)
                    .background(Color.black)

                HStack {
                    Label("本地已缓存实录视频 · \(provider.shortTitle)", systemImage: "checkmark.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(Color.green)
                    Spacer()
                    Button {
                        requestOpenInBrowser(provider.bilibiliVideoURL)
                    } label: {
                        Text("浏览器看更多")
                            .font(.caption2)
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(.secondarySystemGroupedBackground))
            }
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .shadow(color: Color.black.opacity(0.12), radius: 8, x: 0, y: 4)
        } else {
            VStack(spacing: 6) {
                animatedWalkthroughPlayer(for: provider)
                if isLoadingVideo {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("正在检查并下载离线实录视频…")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                } else if let note = videoDownloadStatus {
                    Text(note)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func loadTutorialVideo(for provider: GuideProvider) {
        videoLoadTask?.cancel()
        avPlayer?.pause()
        avPlayer = nil
        videoDownloadStatus = nil

        // 1. Check bundled MP4 or locally cached MP4 first (instant offline playback)
        if let localURL = TutorialVideoStore.existingLocalVideoURL(for: provider.videoSlug) {
            avPlayer = AVPlayer(url: localURL)
            return
        }

        // 2. Try downloading from Supabase public `tutorials/{slug}.mp4`
        isLoadingVideo = true
        videoLoadTask = Task {
            let downloaded = await TutorialVideoStore.downloadAndCacheIfAvailable(slug: provider.videoSlug)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                isLoadingVideo = false
                if let fileURL = downloaded, selectedTab == provider {
                    avPlayer = AVPlayer(url: fileURL)
                } else if selectedTab == provider {
                    videoDownloadStatus = "云端暂未上传 \(provider.shortTitle) 实录视频（上传至 Supabase tutorials/\(provider.videoSlug).mp4 后自动缓存播放），下方可直接在浏览器看实录。"
                }
            }
        }
    }

    // MARK: - Built-in Animated Walkthrough Fallback

    private func animatedWalkthroughPlayer(for provider: GuideProvider) -> some View {
        let steps = provider.steps
        let safeIdx = min(currentStepIndex, max(0, steps.count - 1))
        let activeStep = steps[safeIdx]

        return VStack(spacing: 0) {
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.08, green: 0.11, blue: 0.18), provider.accentColor.opacity(0.65)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("步骤演示 · \(provider.shortTitle)", systemImage: "film")
                            .font(.caption2)
                            .fontWeight(.semibold)
                            .foregroundStyle(Color.white.opacity(0.9))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.35), in: Capsule())
                        Spacer()
                        Text("第 \(safeIdx + 1) / \(steps.count) 步")
                            .font(.caption2)
                            .fontWeight(.bold)
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.18), in: Capsule())
                    }

                    Spacer()

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Image(systemName: activeStep.visualIcon)
                                .font(.title2)
                                .foregroundStyle(Color.white)
                                .frame(width: 38, height: 38)
                                .background(provider.accentColor, in: RoundedRectangle(cornerRadius: 10))

                            Text(activeStep.title)
                                .font(.headline)
                                .foregroundStyle(Color.white)
                        }

                        Text(activeStep.detail)
                            .font(.caption)
                            .foregroundStyle(Color.white.opacity(0.88))
                            .lineLimit(3)

                        HStack(spacing: 6) {
                            Image(systemName: "hand.point.up.left.fill")
                                .font(.caption)
                                .foregroundStyle(Color.yellow)
                                .scaleEffect(pulseHighlight ? 1.15 : 0.92)
                            Text(activeStep.uiPathHint)
                                .font(.caption2)
                                .fontWeight(.semibold)
                                .foregroundStyle(Color.white)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color.black.opacity(0.42), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.yellow.opacity(pulseHighlight ? 0.9 : 0.3), lineWidth: 1.2)
                        )
                    }

                    Spacer()
                }
                .padding(14)
            }
            .frame(height: 210)

            VStack(spacing: 8) {
                HStack(spacing: 4) {
                    ForEach(0..<steps.count, id: \.self) { idx in
                        GeometryReader { barGeo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.22))
                                Capsule()
                                    .fill(Color.white)
                                    .frame(width: barGeo.size.width * progressForBar(idx, active: safeIdx))
                            }
                        }
                        .frame(height: 3)
                        .onTapGesture {
                            currentStepIndex = idx
                            stepProgress = 0
                        }
                    }
                }

                HStack {
                    Button {
                        currentStepIndex = (safeIdx - 1 + steps.count) % steps.count
                        stepProgress = 0
                    } label: {
                        Image(systemName: "backward.frame.fill")
                            .foregroundStyle(Color.white)
                    }

                    Button {
                        isPlayingDemo.toggle()
                    } label: {
                        Image(systemName: isPlayingDemo ? "pause.circle.fill" : "play.circle.fill")
                            .font(.title2)
                            .foregroundStyle(Color.white)
                    }
                    .padding(.horizontal, 8)

                    Button {
                        currentStepIndex = (safeIdx + 1) % steps.count
                        stepProgress = 0
                    } label: {
                        Image(systemName: "forward.frame.fill")
                            .foregroundStyle(Color.white)
                    }

                    Spacer()

                    Button {
                        requestOpenInBrowser(provider.bilibiliVideoURL)
                    } label: {
                        Label("浏览器看实录视频", systemImage: "safari")
                            .font(.caption2)
                            .fontWeight(.semibold)
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.pink.opacity(0.85), in: Capsule())
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(red: 0.08, green: 0.10, blue: 0.15))
        }
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .shadow(color: Color.black.opacity(0.12), radius: 8, x: 0, y: 4)
    }

    private func progressForBar(_ index: Int, active: Int) -> CGFloat {
        if index < active { return 1.0 }
        if index > active { return 0.0 }
        return CGFloat(stepProgress)
    }

    private func startDemoLoop() {
        playerTask?.cancel()
        playerTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard !Task.isCancelled else { break }
                await MainActor.run {
                    guard isPlayingDemo && avPlayer == nil else { return }
                    stepProgress += 0.028
                    if Int(stepProgress * 10) % 4 == 0 {
                        withAnimation(.easeInOut(duration: 0.35)) {
                            pulseHighlight.toggle()
                        }
                    }
                    if stepProgress >= 1.0 {
                        stepProgress = 0
                        let total = selectedTab.steps.count
                        currentStepIndex = (currentStepIndex + 1) % max(1, total)
                    }
                }
            }
        }
    }

    private func requestOpenInBrowser(_ urlString: String) {
        guard let url = URL(string: urlString) else { return }
        pendingExternalURL = url
        showBrowserPicker = true
    }

    // MARK: - Overview & External Browser Links

    private func overviewCard(for provider: GuideProvider) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: provider.iconName)
                    .font(.title2)
                    .foregroundStyle(provider.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(provider.fullTitle)
                        .font(.headline)
                    Text(provider.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            HStack(spacing: 8) {
                badgeTag(text: provider.networkTag, color: provider.domesticDirect ? .green : .orange)
                badgeTag(text: provider.imageEditTag, color: provider.supportsImageEdit ? .blue : .gray)
                badgeTag(text: provider.costTag, color: .purple)
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private func quickLinksCard(for provider: GuideProvider) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("在浏览器中打开（可自选浏览器）")
                .font(.subheadline)
                .fontWeight(.semibold)

            Button {
                requestOpenInBrowser(provider.consoleURL)
            } label: {
                HStack {
                    Image(systemName: "key.fill")
                    Text("跳转浏览器打开 \(provider.shortTitle) 官方控制台")
                        .fontWeight(.medium)
                    Spacer()
                    Image(systemName: "arrow.up.right.square")
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 12)
                .foregroundStyle(Color.white)
                .background(provider.accentColor, in: RoundedRectangle(cornerRadius: 10))
            }

            HStack(spacing: 10) {
                Button {
                    requestOpenInBrowser(provider.bilibiliVideoURL)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "play.tv.fill")
                        Text("浏览器看 B站教程")
                            .font(.subheadline)
                            .fontWeight(.medium)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .foregroundStyle(Color.pink)
                    .background(Color.pink.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                }

                Button {
                    requestOpenInBrowser(provider.youtubeVideoURL)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "play.rectangle.fill")
                        Text("浏览器看 YouTube")
                            .font(.subheadline)
                            .fontWeight(.medium)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .foregroundStyle(Color.red)
                    .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private func stepByStepSection(for provider: GuideProvider) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("分步图文操作指南（点卡片可同步切换上方演示）")
                .font(.subheadline)
                .fontWeight(.semibold)

            ForEach(Array(provider.steps.enumerated()), id: \.offset) { index, step in
                Button {
                    currentStepIndex = index
                    stepProgress = 0
                    avPlayer?.seek(to: CMTime(seconds: Double(index * 4), preferredTimescale: 600))
                    avPlayer?.play()
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .center, spacing: 10) {
                            Text("\(index + 1)")
                                .font(.caption)
                                .fontWeight(.bold)
                                .foregroundStyle(Color.white)
                                .frame(width: 24, height: 24)
                                .background(provider.accentColor, in: Circle())

                            Text(step.title)
                                .font(.subheadline)
                                .fontWeight(.semibold)
                                .foregroundStyle(.primary)
                        }

                        Text(step.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)

                        if !step.uiPathHint.isEmpty {
                            HStack(spacing: 6) {
                                Image(systemName: "cursorarrow.click.2")
                                    .font(.caption2)
                                    .foregroundStyle(provider.accentColor)
                                Text(step.uiPathHint)
                                    .font(.caption2)
                                    .fontWeight(.medium)
                                    .foregroundStyle(provider.accentColor)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(provider.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14)
                            .stroke(currentStepIndex == index ? provider.accentColor : Color.clear, lineWidth: 1.5)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func tipsCard(for provider: GuideProvider) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("注意事项", systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundStyle(Color.orange)

            Text(provider.importantNote)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
    }

    private func badgeTag(text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2)
            .fontWeight(.medium)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .foregroundStyle(color)
            .background(color.opacity(0.12), in: Capsule())
    }
}

// MARK: - Local & Cloud Tutorial MP4 Cache

private enum TutorialVideoStore {
    private static var cacheDirectory: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let dir = caches.appendingPathComponent("SnapOCRTutorials", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    static func existingLocalVideoURL(for slug: String) -> URL? {
        if let bundled = Bundle.main.url(forResource: "tutorial_\(slug)", withExtension: "mp4") {
            return bundled
        }
        let cached = cacheDirectory.appendingPathComponent("\(slug).mp4")
        if FileManager.default.fileExists(atPath: cached.path) {
            return cached
        }
        return nil
    }

    static func downloadAndCacheIfAvailable(slug: String) async -> URL? {
        let root = AuthManager.shared.supabaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let remoteURL = URL(string: "\(root)/storage/v1/object/public/tutorials/\(slug).mp4") else {
            return nil
        }
        var request = URLRequest(url: remoteURL, timeoutInterval: 20)
        request.httpMethod = "GET"
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  data.count > 10_000 else {
                return nil
            }
            let target = cacheDirectory.appendingPathComponent("\(slug).mp4")
            try data.write(to: target, options: .atomic)
            return target
        } catch {
            return nil
        }
    }
}

// MARK: - External Browser Picker

@MainActor
private enum ExternalBrowserOption: String, CaseIterable, Identifiable {
    case safari
    case chrome
    case edge
    case firefox
    case quark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .safari: return "Safari 浏览器（默认）"
        case .chrome: return "Google Chrome"
        case .edge: return "Microsoft Edge"
        case .firefox: return "Firefox"
        case .quark: return "夸克浏览器"
        }
    }

    static func availableOptions() -> [ExternalBrowserOption] {
        var result: [ExternalBrowserOption] = [.safari]
        let app = UIApplication.shared
        if let u = URL(string: "googlechromes://"), app.canOpenURL(u) { result.append(.chrome) }
        if let u = URL(string: "microsoft-edge-https://"), app.canOpenURL(u) { result.append(.edge) }
        if let u = URL(string: "firefox://"), app.canOpenURL(u) { result.append(.firefox) }
        if let u = URL(string: "quark://"), app.canOpenURL(u) { result.append(.quark) }
        return result
    }

    func open(_ url: URL) {
        let app = UIApplication.shared
        switch self {
        case .safari:
            app.open(url)
        case .chrome:
            let replaced = url.absoluteString
                .replacingOccurrences(of: "https://", with: "googlechromes://")
                .replacingOccurrences(of: "http://", with: "googlechrome://")
            app.open(URL(string: replaced) ?? url)
        case .edge:
            let replaced = url.absoluteString.replacingOccurrences(of: "https://", with: "microsoft-edge-https://")
            app.open(URL(string: replaced) ?? url)
        case .firefox:
            let encoded = url.absoluteString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? url.absoluteString
            app.open(URL(string: "firefox://open-url?url=\(encoded)") ?? url)
        case .quark:
            let encoded = url.absoluteString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? url.absoluteString
            app.open(URL(string: "quark://\(encoded)") ?? url)
        }
    }
}

// MARK: - Guide Data Model

private struct GuideStep {
    let title: String
    let detail: String
    let uiPathHint: String
    let visualIcon: String
}

private enum GuideProvider: String, CaseIterable, Identifiable {
    case doubao
    case wanx
    case deepSeek
    case openAI

    var id: String { rawValue }
    var videoSlug: String { rawValue.lowercased() }

    var shortTitle: String {
        switch self {
        case .doubao: return "豆包"
        case .wanx: return "通义万相"
        case .deepSeek: return "DeepSeek"
        case .openAI: return "ChatGPT"
        }
    }

    var fullTitle: String {
        switch self {
        case .doubao: return "豆包 · 火山引擎方舟（Ark）"
        case .wanx: return "通义万相 · 阿里云百炼（DashScope）"
        case .deepSeek: return "DeepSeek 开放平台"
        case .openAI: return "OpenAI Platform（ChatGPT API）"
        }
    }

    var subtitle: String {
        switch self {
        case .doubao: return "国内直连最快，一站式支持文字增强 + AI 无痕改字"
        case .wanx: return "阿里云官方平台，支持千问视觉诊断与通义万相蒙版局部重绘"
        case .deepSeek: return "中文理解极强、价格极低，适合文字纠错/翻译/总结"
        case .openAI: return "综合图文编辑效果顶尖（gpt-image-1 + gpt-4o）"
        }
    }

    var iconName: String {
        switch self {
        case .doubao: return "flame.fill"
        case .wanx: return "cloud.fill"
        case .deepSeek: return "brain.head.profile"
        case .openAI: return "sparkles"
        }
    }

    var accentColor: Color {
        switch self {
        case .doubao: return .blue
        case .wanx: return .orange
        case .deepSeek: return .indigo
        case .openAI: return .teal
        }
    }

    var domesticDirect: Bool { self != .openAI }
    var supportsImageEdit: Bool { self != .deepSeek }

    var networkTag: String { domesticDirect ? "国内直连" : "需海外网络" }
    var imageEditTag: String { supportsImageEdit ? "支持 AI 修图" : "仅文本增强" }

    var costTag: String {
        switch self {
        case .doubao: return "新号有免费额度"
        case .wanx: return "新号送免费额度"
        case .deepSeek: return "几元可用很久"
        case .openAI: return "最低充值 $5"
        }
    }

    var consoleURL: String {
        switch self {
        case .doubao: return "https://console.volcengine.com/ark/region:ark+cn-beijing/apiKey"
        case .wanx: return "https://bailian.console.aliyun.com/?apiKey=1#/api-key"
        case .deepSeek: return "https://platform.deepseek.com/api_keys"
        case .openAI: return "https://platform.openai.com/api-keys"
        }
    }

    var bilibiliVideoURL: String {
        switch self {
        case .doubao:
            return "https://search.bilibili.com/all?keyword=%E7%81%AB%E5%B1%B1%E5%BC%95%E6%93%8E%E8%B1%86%E5%8C%85API%20Key%E8%8E%B7%E5%8F%96%E6%95%99%E7%A8%8B"
        case .wanx:
            return "https://search.bilibili.com/all?keyword=%E9%98%BF%E9%87%8C%E4%BA%91%E7%99%BE%E7%82%BC%20%E9%80%9A%E4%B9%89%E4%B8%87%E7%9B%B8%20API%20Key%E8%8E%B7%E5%8F%96%E6%95%99%E7%A8%8B"
        case .deepSeek:
            return "https://search.bilibili.com/all?keyword=DeepSeek%20API%20Key%E8%8E%B7%E5%8F%96%E6%95%99%E7%A8%8B"
        case .openAI:
            return "https://search.bilibili.com/all?keyword=OpenAI%20ChatGPT%20API%20Key%E7%94%B3%E8%AF%B7%E6%95%99%E7%A8%8B"
        }
    }

    var youtubeVideoURL: String {
        switch self {
        case .doubao:
            return "https://www.youtube.com/results?search_query=%E7%81%AB%E5%B1%B1%E5%BC%95%E6%93%8E+%E8%B1%86%E5%8C%85+API+Key+%E6%95%99%E7%A8%8B"
        case .wanx:
            return "https://www.youtube.com/results?search_query=%E9%98%BF%E9%87%8C%E4%BA%91%E7%99%BE%E7%82%BC+DashScope+API+Key+%E6%95%99%E7%A8%8B"
        case .deepSeek:
            return "https://www.youtube.com/results?search_query=DeepSeek+API+Key+tutorial"
        case .openAI:
            return "https://www.youtube.com/results?search_query=OpenAI+API+Key+how+to+get"
        }
    }

    var steps: [GuideStep] {
        switch self {
        case .doubao:
            return [
                GuideStep(
                    title: "登录火山引擎方舟控制台",
                    detail: "点击下方按钮在浏览器打开火山引擎方舟（支持手机号或抖音扫码），实名认证即享免费额度。",
                    uiPathHint: "控制台首页 → 火山方舟（Ark）",
                    visualIcon: "person.badge.key.fill"
                ),
                GuideStep(
                    title: "开通 Doubao 与 Seedream 模型",
                    detail: "在「开通管理」启用豆包对话和 Seedream 图像编辑模型。",
                    uiPathHint: "左侧菜单 → 开通管理 → 选择模型",
                    visualIcon: "checkmark.shield.fill"
                ),
                GuideStep(
                    title: "创建并复制 API Key",
                    detail: "进入「API Key 管理」，点击「创建 API Key」，命名如 SnapOCR 并复制密钥。",
                    uiPathHint: "左侧菜单 → API Key 管理 → 创建 API Key",
                    visualIcon: "key.fill"
                ),
                GuideStep(
                    title: "回到 App 粘贴并检测已开通模型",
                    detail: "在「AI 模型配置」选择豆包，粘贴 Key 后点击「检测并拉取已开通模型」即可使用。",
                    uiPathHint: "App → AI 配置 → 粘贴 Key → 检测已开通模型",
                    visualIcon: "sparkles"
                )
            ]
        case .wanx:
            return [
                GuideStep(
                    title: "登录阿里云百炼控制台",
                    detail: "点击下方按钮在浏览器打开阿里云百炼（支持支付宝或淘宝扫码登录），首次进入确认开通百炼服务。",
                    uiPathHint: "bailian.console.aliyun.com → 登录并开通服务",
                    visualIcon: "person.crop.circle.badge.checkmark"
                ),
                GuideStep(
                    title: "确认地域为「华北2（北京）」",
                    detail: "顶部切换地域至「华北2（北京）」，与 App 自动匹配的 DashScope 国内接口地址保持一致。",
                    uiPathHint: "控制台顶部 → 华北2（北京）",
                    visualIcon: "globe.asia.australia.fill"
                ),
                GuideStep(
                    title: "创建并复制 API Key",
                    detail: "进入右上角头像或左侧菜单「API-KEY」，点击「创建我的 API-KEY」，复制以 sk- 开头的密钥。",
                    uiPathHint: "API-KEY → 创建我的 API-KEY → 复制 sk-...",
                    visualIcon: "key.fill"
                ),
                GuideStep(
                    title: "回到 App 粘贴密钥并保存",
                    detail: "在「AI 模型配置」选择通义万相（接口地址已自动匹配），粘贴密钥后点保存即可使用千问与万相修图。",
                    uiPathHint: "App → AI 配置 → 通义万相 → 粘贴 Key → 保存",
                    visualIcon: "sparkles"
                )
            ]
        case .deepSeek:
            return [
                GuideStep(
                    title: "登录 DeepSeek 开放平台",
                    detail: "在浏览器打开 platform.deepseek.com，支持手机号或微信快捷登录。",
                    uiPathHint: "platform.deepseek.com → 登录",
                    visualIcon: "person.crop.circle.badge.checkmark"
                ),
                GuideStep(
                    title: "微信/支付宝小额充值",
                    detail: "进入「充值」页，充 5~10 元即可满足日常数千次文字纠错、翻译与总结。",
                    uiPathHint: "左侧菜单 → 充值 → 微信/支付宝充值",
                    visualIcon: "yensign.circle.fill"
                ),
                GuideStep(
                    title: "创建 API Key（仅显示一次）",
                    detail: "进入「API keys」，点击「创建 API key」，立刻复制以 sk- 开头的密钥。",
                    uiPathHint: "左侧菜单 → API keys → 创建并复制",
                    visualIcon: "key.fill"
                ),
                GuideStep(
                    title: "粘贴并检测已开通模型",
                    detail: "返回「AI 模型配置」选 DeepSeek，粘贴密钥并点「检测并拉取已开通模型」。",
                    uiPathHint: "App → AI 配置 → 粘贴 sk-... → 保存",
                    visualIcon: "sparkles"
                )
            ]
        case .openAI:
            return [
                GuideStep(
                    title: "打开 OpenAI 开发者平台",
                    detail: "在浏览器打开 platform.openai.com（注意不是 chatgpt.com），用 OpenAI / Google 账号登录。",
                    uiPathHint: "platform.openai.com → Sign in",
                    visualIcon: "globe"
                ),
                GuideStep(
                    title: "在 Billing 充值 API 余额",
                    detail: "进入 Settings → Billing 绑定卡片充值最低 $5（与 ChatGPT Plus/Pro 会员独立）。",
                    uiPathHint: "Settings → Billing → Add to credit balance",
                    visualIcon: "creditcard.fill"
                ),
                GuideStep(
                    title: "创建 Secret Key",
                    detail: "进入 API keys，点击「Create new secret key」，立刻复制以 sk-proj- 开头的密钥。",
                    uiPathHint: "API keys → Create new secret key → Copy",
                    visualIcon: "key.fill"
                ),
                GuideStep(
                    title: "粘贴并检测已开通模型",
                    detail: "在「AI 模型配置」选 ChatGPT，粘贴后点击「检测并拉取已开通模型」即可用 gpt-4o 与 gpt-image-1。",
                    uiPathHint: "App → AI 配置 → 粘贴 sk-proj-... → 保存",
                    visualIcon: "sparkles"
                )
            ]
        }
    }

    var importantNote: String {
        switch self {
        case .doubao:
            return "API Key 保存在 iOS Keychain。请在火山方舟的「开通管理」确认已启用配置的图像模型。"
        case .wanx:
            return "请确保 API Key 是在阿里云百炼「北京」地域创建的；新账号一般自带通义千问与通义万相免费体验额度。"
        case .deepSeek:
            return "DeepSeek 目前为纯文本模型，适合纠错/翻译/总结；若要使用「AI 无痕改字」，请同时配置豆包、通义万相或 ChatGPT。"
        case .openAI:
            return "说明：OpenAI 官方将 ChatGPT Plus/Pro 网页订阅与 API 计费完全分开，第三方 App 需使用 platform.openai.com 单独充值的 API Key。"
        }
    }
}
