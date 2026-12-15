import SwiftUI
import UIKit
import Photos
import AVFoundation

enum WorkspaceMode: Equatable {
    case imageEdit, imageTranslation
}

enum HomeTab: Hashable {
    case hub
    case aiCenter
    case profile
}

struct ContentView: View {
    @StateObject private var aiStore = AIProviderStore.shared
    @StateObject private var authManager = AuthManager.shared
    @StateObject private var historyStore = HistoryStore.shared

    @State private var selectedTab: HomeTab = .hub

    var body: some View {
        TabView(selection: $selectedTab) {
            HomeDashboardView(
                aiStore: aiStore,
                authManager: authManager,
                historyStore: historyStore,
                onSwitchTab: { selectedTab = $0 }
            )
            .tabItem {
                Label("工作台", systemImage: "square.grid.2x2.fill")
            }
            .tag(HomeTab.hub)

            AICenterView(store: aiStore)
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
        .task(id: authManager.currentUser?.id) {
            guard authManager.currentUser?.isCloudVerified == true else { return }
            try? await authManager.syncEditPreferences()
        }
    }
}

// MARK: - Home Dashboard (Categorized Tool Hub + Recent Gallery)

private struct HomeDashboardView: View {
    @ObservedObject var aiStore: AIProviderStore
    @ObservedObject var authManager: AuthManager
    @ObservedObject var historyStore: HistoryStore
    @State private var showCloudGallery = false
    @State private var showRecentGallery = false
    @State private var selectedGalleryFolder: String = "全部"
    @State private var inspectingRecord: HistoryRecord?
    @State private var pendingGalleryAction: GalleryCloudAction?

    private enum GalleryCloudAction: Identifiable {
        case upload(HistoryRecord), delete(HistoryRecord)

        var record: HistoryRecord {
            switch self {
            case .upload(let record), .delete(let record): record
            }
        }

        var id: UUID { record.id }

        var isDeletion: Bool {
            if case .delete = self { return true }
            return false
        }

        var title: String { isDeletion ? "删除云端副本？" : "上传这项作品？" }
    }

    private var localWorks: [HistoryRecord] { historyStore.localWorks(for: authManager.currentUser?.id) }

    let onSwitchTab: (HomeTab) -> Void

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
                            OCRWorkspaceView(initialMode: .imageEdit, aiStore: aiStore, historyStore: historyStore)
                        } label: {
                            toolCard(
                                title: "图片原位改字",
                                subtitle: "原位改字、整图精修\n文字提取与 AI 助手",
                                icon: "wand.and.stars",
                                gradient: [Color(red: 0.42, green: 0.30, blue: 0.95), Color(red: 0.62, green: 0.38, blue: 0.98)],
                                badge: "热门"
                            )
                        }
                        .buttonStyle(.plain)

                        NavigationLink {
                            PhotoStudioView(store: aiStore)
                        } label: {
                            toolCard(title: "图片编辑", subtitle: "本地调色、AI 消除\n局部替换与换背景",
                                     icon: "photo.artframe", gradient: [.indigo, .teal], badge: "AI")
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

                        NavigationLink {
                            DocumentVaultView()
                        } label: {
                            toolCard(
                                title: "文档与证件扫描",
                                subtitle: "自动切边 · 多页 PDF\n1:1 拼版与防盗水印",
                                icon: "doc.viewfinder",
                                gradient: [Color(red: 0.95, green: 0.52, blue: 0.16), Color(red: 0.98, green: 0.68, blue: 0.24)],
                                badge: "新功能"
                            )
                        }
                        .buttonStyle(.plain)

                        NavigationLink {
                            OCRWorkspaceView(initialMode: .imageTranslation, aiStore: aiStore, historyStore: historyStore)
                        } label: {
                            toolCard(
                                title: "拍照全图翻译",
                                subtitle: "支持系统离线与 AI 翻译\n可生成 AI 无痕译图",
                                icon: "character.bubble.fill",
                                gradient: [Color(red: 0.88, green: 0.25, blue: 0.45), Color(red: 0.96, green: 0.42, blue: 0.55)],
                                badge: "离线 / AI"
                            )
                        }
                        .buttonStyle(.plain)

                        Button {
                            onSwitchTab(.profile)
                        } label: {
                            toolCard(
                                title: "账号与云端权益",
                                subtitle: authManager.isLoggedIn ? "已登录：\(authManager.currentUser?.nickname ?? "")" : "密码直登 / 6 位注册\n多端账号互通",
                                icon: "person.crop.circle.badge.checkmark",
                                gradient: [Color(red: 0.24, green: 0.30, blue: 0.42), Color(red: 0.36, green: 0.44, blue: 0.58)],
                                badge: authManager.isLoggedIn ? "已登录" : "未登录"
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    if !localWorks.isEmpty || authManager.currentUser?.isCloudVerified == true {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 10) {
                                Button {
                                    withAnimation(.easeInOut(duration: 0.22)) {
                                        showRecentGallery.toggle()
                                    }
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: showRecentGallery ? "chevron.down.circle.fill" : "chevron.right.circle.fill")
                                            .font(.subheadline)
                                            .foregroundStyle(Color.indigo)
                                        Text("最近作品画廊")
                                            .font(.headline)
                                            .foregroundStyle(.primary)
                                        Text("\(localWorks.count) 项")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Text(showRecentGallery ? "收起" : "展开")
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(Color.indigo)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if historyStore.isSyncingCloud {
                                    ProgressView()
                                        .scaleEffect(0.75)
                                }

                                if authManager.currentUser?.isCloudVerified == true {
                                    Button {
                                        showCloudGallery = true
                                    } label: {
                                        Label("云端管理", systemImage: "icloud")
                                            .font(.caption.weight(.medium))
                                    }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(Color.accentColor)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                            if let status = historyStore.cloudSyncStatus {
                                Text(status).font(.caption).foregroundStyle(.secondary)
                            }

                            if showRecentGallery {
                                let localFolders = historyStore.allLocalFolders(for: authManager.currentUser?.id)
                                let filteredWorks = selectedGalleryFolder == "全部"
                                    ? localWorks
                                    : localWorks.filter { $0.displayFolder == selectedGalleryFolder }
                                if localWorks.isEmpty {
                                    Text("还没有本地作品。拍照识字或保存改图后，作品会显示在这里。")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 4)
                                } else {
                                    if !localFolders.isEmpty {
                                        ScrollView(.horizontal, showsIndicators: false) {
                                            HStack(spacing: 8) {
                                                ForEach(["全部"] + localFolders, id: \.self) { folder in
                                                    let active = selectedGalleryFolder == folder
                                                    Button {
                                                        selectedGalleryFolder = folder
                                                    } label: {
                                                        Text(folder)
                                                            .font(.caption.weight(active ? .semibold : .regular))
                                                            .padding(.horizontal, 10)
                                                            .padding(.vertical, 5)
                                                            .background(
                                                                active ? Color.indigo : Color(.secondarySystemGroupedBackground),
                                                                in: Capsule()
                                                            )
                                                            .foregroundStyle(active ? Color.white : Color.primary)
                                                    }
                                                    .buttonStyle(.plain)
                                                }
                                            }
                                        }
                                    }

                                    ScrollView(.horizontal, showsIndicators: false) {
                                        HStack(spacing: 12) {
                                            ForEach(filteredWorks) { record in
                                                Button {
                                                    inspectingRecord = record
                                                } label: {
                                                    historyCard(record: record)
                                                }
                                                .buttonStyle(.plain)
                                                .contextMenu {
                                                    Button {
                                                        inspectingRecord = record
                                                    } label: {
                                                        Label("查看修改历史与详情", systemImage: "clock.arrow.circlepath")
                                                    }
                                                    if authManager.currentUser?.isCloudVerified == true {
                                                        if record.isSyncedToCloud {
                                                            Button(role: .destructive) {
                                                                pendingGalleryAction = .delete(record)
                                                            } label: {
                                                                Label("删除云端副本", systemImage: "icloud.slash")
                                                            }
                                                            .disabled(historyStore.isSyncingCloud)
                                                        } else {
                                                            Button {
                                                                pendingGalleryAction = .upload(record)
                                                            } label: {
                                                                Label("上传到云端", systemImage: "icloud.and.arrow.up")
                                                            }
                                                            .disabled(historyStore.isSyncingCloud)
                                                        }
                                                    } else if !record.isSyncedToCloud {
                                                        Button {
                                                            onSwitchTab(.profile)
                                                        } label: {
                                                            Label("登录后上传到云端", systemImage: "icloud.and.arrow.up")
                                                        }
                                                    }
                                                    Button(role: .destructive) {
                                                        historyStore.deleteLocal(record)
                                                    } label: {
                                                        Label("删除本地作品", systemImage: "trash")
                                                    }
                                                    .disabled(historyStore.isSyncingCloud)
                                                }
                                            }
                                        }
                                    }
                                    .transition(.opacity.combined(with: .move(edge: .top)))
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Color(.systemGroupedBackground))
            .navigationBarTitleDisplayMode(.inline)
        }
        .sheet(isPresented: $showCloudGallery) {
            CloudGalleryView(store: historyStore, auth: authManager)
        }
        .sheet(item: $inspectingRecord) { record in
            HistoryRecordDetailSheet(
                record: record,
                historyStore: historyStore,
                aiStore: aiStore
            )
        }
        .alert(pendingGalleryAction?.title ?? "", isPresented: Binding(
            get: { pendingGalleryAction != nil },
            set: { if !$0 { pendingGalleryAction = nil } }
        ), presenting: pendingGalleryAction) { action in
            Button(action.isDeletion ? "删除云端副本" : "上传", role: action.isDeletion ? .destructive : nil) {
                Task {
                    switch action {
                    case .upload(let record):
                        await historyStore.uploadSelected([record.id])
                    case .delete(let record):
                        if let path = record.cloudImagePath {
                            await historyStore.deleteCloudWork(id: record.id, imagePath: path)
                        }
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: { action in
            if action.isDeletion {
                Text("本机作品可以继续使用。")
            } else {
                Text("将「\(action.record.summaryTitle)」的图片和识别文字上传到当前账号。")
            }
        }

    }

    private func historyCard(record: HistoryRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                if let thumb = historyStore.loadImage(for: record) {
                    Image(uiImage: thumb)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 136, height: 96)
                        .clipped()
                } else {
                    Color(.tertiarySystemFill)
                        .frame(width: 136, height: 96)
                }

                if record.revisionList.count > 1 {
                    Text("\(record.revisionList.count - 1) 轮历史")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.indigo.opacity(0.88), in: Capsule())
                        .padding(6)
                } else if record.editedCount > 0 {
                    Text("改字 \(record.editedCount)")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.purple.opacity(0.85), in: Capsule())
                        .padding(6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            Text(record.summaryTitle)
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundStyle(.primary)
                .lineLimit(1)

            HStack(spacing: 4) {
                Text(record.displayFolder)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.indigo)
                    .lineLimit(1)
                Text("· \(record.relativeDateText)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                if record.isSyncedToCloud {
                    Image(systemName: "icloud.fill")
                        .font(.caption2)
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .padding(8)
        .frame(width: 152)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var headerBanner: some View {
        HStack(alignment: .center) {
            HStack(spacing: 10) {
                Image("BrandLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 38, height: 38)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .shadow(color: Color.indigo.opacity(0.20), radius: 5, x: 0, y: 2)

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
            OCRWorkspaceView(initialMode: .imageEdit, aiStore: aiStore, historyStore: historyStore)
        } label: {
            ZStack(alignment: .bottomTrailing) {
                LinearGradient(
                    colors: [
                        Color(red: 0.08, green: 0.14, blue: 0.34),
                        Color(red: 0.22, green: 0.30, blue: 0.80),
                        Color(red: 0.14, green: 0.58, blue: 0.88)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                Image(systemName: "viewfinder.circle.fill")
                    .font(.system(size: 112))
                    .foregroundStyle(Color.white.opacity(0.10))
                    .offset(x: 18, y: 22)

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("图片工作台")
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

                    Text("识别图中文字 · 滑动对比原图 · 8 种艺术字")
                        .font(.caption)
                        .foregroundStyle(Color.white.opacity(0.85))
                }
                .padding(18)
            }
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .shadow(color: Color.indigo.opacity(0.22), radius: 12, x: 0, y: 6)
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

// MARK: - Immersive Darkroom Studio (OCR + In-Place Text Edit + Compare Slider + Laser Scan)

private struct HistoryRecordDetailSheet: View {
    let record: HistoryRecord
    @ObservedObject var historyStore: HistoryStore
    @ObservedObject var aiStore: AIProviderStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("作品概览") {
                    if let img = historyStore.loadImage(for: record) {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: 260)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    LabeledContent("所属分组", value: record.displayFolder)
                    LabeledContent("保存时间", value: record.relativeDateText)
                    LabeledContent("修改轮数", value: "\(max(record.editedCount, max(0, record.revisionList.count - 1))) 轮")
                    if let img = historyStore.loadImage(for: record) {
                        NavigationLink {
                            OCRWorkspaceView(
                                initialMode: .imageEdit,
                                aiStore: aiStore,
                                historyStore: historyStore,
                                preloadImage: img
                            )
                        } label: {
                            Label("基于当前结果继续改字", systemImage: "wand.and.stars")
                                .fontWeight(.semibold)
                        }
                    }
                }

                if !record.revisionList.isEmpty {
                    Section("本次修改历史（原图与每轮生成图 · 共 \(record.revisionList.count) 步）") {
                        ForEach(record.revisionList) { rev in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(rev.title)
                                        .font(.subheadline.weight(.semibold))
                                    Spacer()
                                    if !rev.model.isEmpty {
                                        Text(rev.model)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    } else if !rev.provider.isEmpty {
                                        Text(rev.provider)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                if !rev.instruction.isEmpty {
                                    Text("提问 / 指令：\(rev.instruction)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                if let revImg = historyStore.loadRevisionImage(filename: rev.imageFilename) {
                                    Image(uiImage: revImg)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(maxWidth: .infinity, maxHeight: 200)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    NavigationLink {
                                        OCRWorkspaceView(
                                            initialMode: .imageEdit,
                                            aiStore: aiStore,
                                            historyStore: historyStore,
                                            preloadImage: revImg
                                        )
                                    } label: {
                                        Label("从这一步继续改字", systemImage: "arrow.uturn.right")
                                            .font(.caption.weight(.medium))
                                    }
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                } else {
                    Section("修改历史") {
                        Text("该作品为早期保存的单图记录；后续保存的改字/修图作品会自动保留原图、每轮指令及生成效果图。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(record.summaryTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
    }
}

private struct CloudGalleryView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: HistoryStore
    @ObservedObject var auth: AuthManager
    @State private var selected: Set<UUID> = []
    @State private var folderInput: String = ""
    @State private var duplicateFolderMatch: String?
    @State private var pendingDeletion: CloudWorkRow?
    @State private var pendingFolderDeletion: String?
    @State private var confirmDeleteLocalSelected = false
    @State private var previewingWork: CloudWorkRow?

    private var localWorks: [HistoryRecord] { store.localWorks(for: auth.currentUser?.id) }
    private var selectedIDs: Set<UUID> { selected.intersection(localWorks.map(\.id)) }
    private var selectedUploadableIDs: Set<UUID> {
        Set(localWorks.filter { selectedIDs.contains($0.id) && !$0.isSyncedToCloud }.map(\.id))
    }
    private var existingFolders: [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for f in store.remoteFolders(for: auth.currentUser?.id) + store.allLocalFolders(for: auth.currentUser?.id) {
            guard f != "默认分组" else { continue }
            if seen.insert(f.lowercased()).inserted { result.append(f) }
        }
        return result.sorted()
    }
    private var groupedRemoteWorks: [(folder: String, items: [CloudWorkRow])] {
        let works = store.remoteWorks(for: auth.currentUser?.id)
        let dict = Dictionary(grouping: works, by: { $0.displayFolder })
        return dict.keys.sorted { a, b in
            if a == "默认分组" { return false }
            if b == "默认分组" { return true }
            return a < b
        }.map { ($0, dict[$0] ?? []) }
    }

    private func triggerUpload() {
        let ids = selectedUploadableIDs
        guard !ids.isEmpty else { return }
        let trimmed = folderInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, let matched = store.existingFolderMatch(named: trimmed, for: auth.currentUser?.id) {
            duplicateFolderMatch = matched
            return
        }
        Task {
            await store.uploadSelected(ids, folderName: trimmed)
            selected.subtract(ids)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if store.cloudSyncStatus != nil || store.isSyncingCloud {
                    Section {
                        if let status = store.cloudSyncStatus {
                            Text(status).font(.footnote)
                        }
                        if store.isSyncingCloud { ProgressView("正在处理…") }
                    }
                }
                Section {
                    ForEach(localWorks) { work in
                        HStack(spacing: 10) {
                            Button {
                                if !selected.insert(work.id).inserted { selected.remove(work.id) }
                            } label: {
                                HStack(spacing: 10) {
                                    if let image = store.loadImage(for: work) {
                                        Image(uiImage: image)
                                            .resizable().scaledToFill()
                                            .frame(width: 46, height: 42)
                                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                            .accessibilityHidden(true)
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 4) {
                                            Text(work.summaryTitle).lineLimit(1)
                                            if work.isSyncedToCloud {
                                                Image(systemName: "icloud.fill")
                                                    .font(.caption2)
                                                    .foregroundStyle(Color.accentColor)
                                            }
                                        }
                                        HStack(spacing: 6) {
                                            Text(work.displayFolder)
                                                .font(.caption2)
                                                .foregroundStyle(Color.indigo)
                                            Text("· \(work.relativeDateText)")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    Image(systemName: selected.contains(work.id) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selected.contains(work.id) ? Color.accentColor : Color.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected.contains(work.id) ? .isSelected : [])

                            Button(role: .destructive) {
                                selected.remove(work.id)
                                store.deleteLocal(work)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
                                    .foregroundStyle(Color.red.opacity(0.85))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if localWorks.isEmpty {
                        Text("暂无本地作品。").foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Image(systemName: "folder.badge.plus")
                                    .foregroundStyle(Color.accentColor)
                                TextField("输入分组文件夹名称（留空归入默认分组）", text: $folderInput)
                                    .font(.subheadline)
                                if !folderInput.isEmpty {
                                    Button { folderInput = "" } label: {
                                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            if !existingFolders.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 6) {
                                        Text("已有分组:").font(.caption2).foregroundStyle(.secondary)
                                        ForEach(existingFolders, id: \.self) { folder in
                                            Button(folder) {
                                                folderInput = folder
                                            }
                                            .font(.caption2)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(
                                                folderInput.lowercased() == folder.lowercased() ? Color.accentColor.opacity(0.22) : Color(.tertiarySystemGroupedBackground),
                                                in: Capsule()
                                            )
                                        }
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 2)

                        Button(selectedIDs.count == localWorks.count ? "取消全选" : "全选（\(localWorks.count)）") {
                            selected = selectedIDs.count == localWorks.count ? [] : Set(localWorks.map(\.id))
                        }

                        Button {
                            let tag = folderInput.trimmingCharacters(in: .whitespacesAndNewlines)
                            store.setLocalFolder(selectedIDs, folderName: tag)
                            store.cloudSyncStatus = "已将 \(selectedIDs.count) 项本地作品归入「\(tag.isEmpty ? "默认分组" : tag)」。"
                        } label: {
                            let tag = folderInput.trimmingCharacters(in: .whitespacesAndNewlines)
                            Label(tag.isEmpty ? "设为默认分组（\(selectedIDs.count)）" : "本地归入分组「\(tag)」（\(selectedIDs.count)）", systemImage: "folder")
                        }
                        .disabled(selectedIDs.isEmpty)

                        Button {
                            triggerUpload()
                        } label: {
                            let tag = folderInput.trimmingCharacters(in: .whitespacesAndNewlines)
                            Text(tag.isEmpty ? "一键上传未同步项（\(selectedUploadableIDs.count)）" : "打包上传到「\(tag)」（\(selectedUploadableIDs.count)）")
                                .fontWeight(.semibold)
                        }
                        .disabled(selectedUploadableIDs.isEmpty)

                        Button(role: .destructive) {
                            confirmDeleteLocalSelected = true
                        } label: {
                            Label("删除所选本地作品（\(selectedIDs.count)）", systemImage: "trash")
                        }
                        .disabled(selectedIDs.isEmpty)
                    }
                } header: {
                    Text("本地作品管理与分组上传")
                } footer: {
                    Text("支持先归类本地分组、直接删除本地作品，或打包上传到云端文件夹；若与云端已有文件夹重名，将先询问是否合并。")
                }

                Section {
                    Button("查看／刷新云端作品") {
                        Task { await store.refreshCloudWorks() }
                    }
                    if groupedRemoteWorks.isEmpty {
                        Text("暂无云端作品，点击上方刷新查看。").font(.footnote).foregroundStyle(.secondary)
                    } else {
                        ForEach(groupedRemoteWorks, id: \.folder) { group in
                            DisclosureGroup {
                                ForEach(group.items) { work in
                                    HStack(spacing: 10) {
                                        Button {
                                            previewingWork = work
                                        } label: {
                                            HStack(spacing: 10) {
                                                Group {
                                                    if let thumb = store.cloudThumbnails[work.id] {
                                                        Image(uiImage: thumb)
                                                            .resizable().scaledToFill()
                                                    } else {
                                                        ZStack {
                                                            Color(.tertiarySystemGroupedBackground)
                                                            Image(systemName: "photo")
                                                                .foregroundStyle(.secondary)
                                                        }
                                                    }
                                                }
                                                .frame(width: 48, height: 44)
                                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                                .task(id: work.id) {
                                                    await store.loadCloudThumbnail(for: work)
                                                }

                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(work.title).lineLimit(1).foregroundStyle(.primary)
                                                    if let date = work.createdAt {
                                                        Text(date.formatted(date: .abbreviated, time: .shortened))
                                                            .font(.caption)
                                                            .foregroundStyle(.secondary)
                                                    }
                                                }
                                            }
                                        }
                                        .buttonStyle(.plain)

                                        Spacer()
                                        Menu {
                                            Button("查看大图") { previewingWork = work }
                                            if !localWorks.contains(where: { $0.id == work.id }) {
                                                Button("下载到本机") { Task { await store.download(work) } }
                                            }
                                            Button("删除云端副本", role: .destructive) { pendingDeletion = work }
                                        } label: {
                                            Image(systemName: "ellipsis.circle")
                                                .accessibilityLabel("管理\(work.title)")
                                        }
                                    }
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: group.folder == "默认分组" ? "tray.full.fill" : "folder.fill")
                                        .foregroundStyle(group.folder == "默认分组" ? Color.secondary : Color.accentColor)
                                    Text(group.folder)
                                        .font(.subheadline.weight(.semibold))
                                    Spacer()
                                    Text("\(group.items.count) 项")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Button(role: .destructive) {
                                        pendingFolderDeletion = group.folder
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.caption)
                                            .foregroundStyle(Color.red.opacity(0.85))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                } header: {
                    Text("云端作品（按分组文件夹）")
                } footer: {
                    Text("点击分组右侧垃圾桶可整组删除该云端文件夹；删除云端副本会保留本机已有的作品。")
                }
            }
            .disabled(store.isSyncingCloud)
            .navigationTitle("作品云端管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .task {
                if store.remoteWorks(for: auth.currentUser?.id).isEmpty {
                    await store.refreshCloudWorks()
                }
            }
            .onChange(of: auth.currentUser?.id) { _, _ in dismiss() }
            .alert("删除所选本地作品？", isPresented: $confirmDeleteLocalSelected) {
                Button("删除（\(selectedIDs.count) 项）", role: .destructive) {
                    let ids = selectedIDs
                    store.deleteLocalBatch(ids)
                    selected.subtract(ids)
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将从本机移除所选 \(selectedIDs.count) 项作品及其本地修改历史（已上传的云端副本不受影响）。")
            }
            .alert("删除整个云端分组？", isPresented: Binding(
                get: { pendingFolderDeletion != nil },
                set: { if !$0 { pendingFolderDeletion = nil } }
            ), presenting: pendingFolderDeletion) { folder in
                Button("整组删除「\(folder)」", role: .destructive) {
                    Task { await store.deleteCloudFolder(folder) }
                }
                Button("取消", role: .cancel) {}
            } message: { folder in
                Text("将删除云端分组「\(folder)」下的全部作品副本，本机已有作品会继续保留。")
            }
            .alert("云端已存在同名分组", isPresented: Binding(
                get: { duplicateFolderMatch != nil },
                set: { if !$0 { duplicateFolderMatch = nil } }
            ), presenting: duplicateFolderMatch) { existing in
                Button("加入已有分组「\(existing)」") {
                    let ids = selectedUploadableIDs
                    duplicateFolderMatch = nil
                    Task {
                        await store.uploadSelected(ids, folderName: existing)
                        selected.subtract(ids)
                    }
                }
                Button("重新命名新建") {
                    folderInput = "\(existing) (2)"
                    duplicateFolderMatch = nil
                }
                Button("取消", role: .cancel) {
                    duplicateFolderMatch = nil
                }
            } message: { existing in
                Text("当前账号云端已有文件夹「\(existing)」。您可以选择将本次所选的 \(selectedUploadableIDs.count) 项待上传作品合并加入该分组，或重新命名新建文件夹。")
            }
            .sheet(item: $previewingWork) { work in
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            if let img = store.cloudThumbnails[work.id] {
                                Image(uiImage: img)
                                    .resizable().scaledToFit()
                                    .frame(maxWidth: .infinity)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            } else {
                                ProgressView("正在加载云端图片…")
                                    .frame(maxWidth: .infinity, minHeight: 180)
                                    .task { await store.loadCloudThumbnail(for: work) }
                            }
                            HStack {
                                Label(work.displayFolder, systemImage: "folder.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.accentColor)
                                Spacer()
                                if let date = work.createdAt {
                                    Text(date.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            if !work.recognized_text.isEmpty {
                                Text(work.recognized_text)
                                    .font(.footnote)
                                    .textSelection(.enabled)
                                    .padding(12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                            }
                        }
                        .padding()
                    }
                    .navigationTitle(work.title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("完成") { previewingWork = nil } }
                    }
                }
            }
            .alert("删除云端副本？", isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            ), presenting: pendingDeletion) { work in
                Button("删除云端副本", role: .destructive) {
                    Task { await store.deleteCloudWork(id: work.id, imagePath: work.image_path) }
                }
                Button("取消", role: .cancel) {}
            } message: { work in
                Text("将从当前账号的云端画廊移除「\(work.title)」。")
            }
        }
    }
}

struct OCRWorkspaceView: View {
    @ObservedObject var aiStore: AIProviderStore
    @ObservedObject var historyStore: HistoryStore
    let preloadImage: UIImage?

    let workspaceMode: WorkspaceMode
    var returnPhoto: ((UIImage) -> Void)?
    @Environment(\.dismiss) private var closeWorkspace
    @State private var showTextExtraction = false
    @State private var showVersionGallery = false
    @State private var sessionVersions: [ImageEditRevision] = []
    @State private var pickedRawImage: UIImage?
    @State private var originalImage: UIImage?
    @State private var currentImage: UIImage?
    @State private var editHistory: [(image: UIImage, blocks: [RecognizedTextBlock], feedback: EditFeedbackRecord)] = []
    @State private var originalBlocks: [RecognizedTextBlock] = []
    @State private var textBlocks: [RecognizedTextBlock] = []
    @State private var recognizedText: String = ""

    @State private var showTextOverlays: Bool = true
    @State private var includeFragmentText: Bool = false
    @State private var showWholeContributionSheet: Bool = false
    @State private var showCompareSlider: Bool = false
    @ObservedObject private var evalService = EvalSampleService.shared

    private var filteredNoiseCount: Int {
        textBlocks.filter(\.isFragmentNoise).count
    }

    private var visibleTextBlocks: [RecognizedTextBlock] {
        if includeFragmentText { return textBlocks }
        let main = textBlocks.filter { !$0.isFragmentNoise }
        return main.isEmpty ? textBlocks : main
    }
    @State private var wholeImageEditor = false
    @State private var editingBlock: RecognizedTextBlock?
    @State private var editorSheetVisible = false
    @State private var pendingEditReview: TextEditReview?
    @State private var editReview: TextEditReview?
    @State private var manualEdit: TextEditReview?
    @State private var initialEditText: String?
    @State private var isProcessing: Bool = false
    @State private var processingHint: String = "正在激光扫描文字..."

    @State private var showCamera = false
    @State private var showPhotoLibrary = false
    @State private var showCropSheet = false
    @State private var activeEditTask: Task<Void, Never>?
    @State private var requestingCameraPermission = false
    @State private var showSourceActionSheet: Bool = false
    @State private var showAISettings: Bool = false
    @State private var errorMessage: String?
    @State private var pendingErrorMessage: String?
    @State private var toastMessage: String?
    @State private var didPreload: Bool = false

    init(
        initialMode: WorkspaceMode,
        aiStore: AIProviderStore,
        historyStore: HistoryStore,
        preloadImage: UIImage? = nil,
        returnPhoto: ((UIImage) -> Void)? = nil
    ) {
        self.returnPhoto = returnPhoto
        self.aiStore = aiStore
        self.historyStore = historyStore
        self.preloadImage = preloadImage
        workspaceMode = initialMode
    }

    var body: some View {
        Group {
            if workspaceMode == .imageEdit {
                darkroomImageEditSection
            } else {
                PhotoTranslationView(
                    image: originalImage, blocks: originalBlocks, recognizing: isProcessing,
                    aiStore: aiStore, openCamera: openCamera, openGallery: openGallery,
                    openCrop: { showCropSheet = true },
                    openAISettings: { showAISettings = true }
                )
                .id(originalImage.map { ObjectIdentifier($0) })
            }
        }
        .navigationTitle(workspaceMode == .imageEdit ? "图片改字" : "拍照全图翻译")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if workspaceMode == .imageEdit {
                    if let currentImage, let returnPhoto {
                        Button("带回") {
                            returnPhoto(currentImage)
                            closeWorkspace()
                        }.disabled(isProcessing)
                    } else if let currentImage {
                        NavigationLink {
                            PhotoStudioView(store: aiStore, initial: currentImage)
                        } label: { Image(systemName: "photo.artframe") }
                        .accessibilityLabel("图片编辑")
                    }
                    Button { errorMessage = EditFeedbackLog.summary } label: {
                        Image(systemName: "chart.bar")
                    }
                    .accessibilityLabel("改字反馈统计")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showAISettings = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                        Text("AI")
                            .font(.subheadline)
                        Circle()
                            .fill(aiStore.apiKey(for: aiStore.selectedProvider).isEmpty ? Color.orange : Color.green)
                            .frame(width: 7, height: 7)
                    }
                }
            }
        }
        .confirmationDialog("选择图片来源", isPresented: $showSourceActionSheet) {
            Button("拍照识别") { openCamera() }
            Button("从相册选择") { openGallery() }
            Button("取消", role: .cancel) {}
        }
        .fullScreenCover(isPresented: $showCamera) {
            ImagePicker(sourceType: .camera, selectedImage: $pickedRawImage)
                .ignoresSafeArea()
        }
        .sheet(isPresented: $showPhotoLibrary) {
            ImagePicker(sourceType: .photoLibrary, selectedImage: $pickedRawImage)
                .ignoresSafeArea()
        }
        .sheet(isPresented: $showAISettings) {
            AICenterView(store: aiStore, showDoneButton: true)
        }
        .sheet(isPresented: $showWholeContributionSheet) {
            if let orig = originalImage, let cur = currentImage {
                let prevImg: UIImage? = sessionVersions.count > 1 ? sessionVersions[sessionVersions.count - 2].image : nil
                let historySteps = sessionVersions.enumerated().map { idx, rev in
                    EvalSessionStep(
                        step: idx + 1,
                        operation: rev.operation,
                        provider: rev.feedback.provider ?? rev.feedback.engine,
                        model: rev.feedback.model ?? "",
                        instruction: rev.instruction.isEmpty ? (rev.replacement ?? "") : rev.instruction,
                        notice: rev.notice ?? ""
                    )
                }
                let lastRev = sessionVersions.last
                EvalContributionSheet(
                    sourceCrop: orig,
                    previousCrop: prevImg,
                    resultCrop: cur,
                    originalText: "",
                    targetText: "",
                    engineUsed: lastRev?.feedback.engine == "本地" ? "local" : "ai",
                    provider: lastRev?.feedback.provider ?? aiStore.selectedProvider.rawValue,
                    model: lastRev?.feedback.model ?? aiStore.activeConfig.imageEditModel,
                    defaultScene: .photoGlobal,
                    defaultOutcome: .success,
                    sessionHistory: historySteps
                )
            }
        }
        .fullScreenCover(isPresented: $showCropSheet) {
            if let imgToCrop = (workspaceMode == .imageTranslation ? originalImage : currentImage) ?? originalImage {
                ImageCropView(sourceImage: imgToCrop) { cropped in
                    runOCR(on: cropped)
                }
            }
        }
        .sheet(isPresented: $showTextExtraction) {
            NavigationStack {
                textExtractSection
                    .padding()
                    .navigationTitle("文字提取")
                    .navigationBarTitleDisplayMode(.inline)
                    .alert("提示", isPresented: Binding(
                        get: { errorMessage != nil },
                        set: { if !$0 { errorMessage = nil } }
                    )) {
                        Button("确定", role: .cancel) { errorMessage = nil }
                    } message: {
                        Text(errorMessage ?? "")
                    }
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { showTextExtraction = false }
                        }
                    }
            }
        }
        .sheet(isPresented: $showVersionGallery) {
            if let canvas = currentImage, let original = originalImage {
                ImageEditVersionGallery(original: original, canvas: canvas, revisions: sessionVersions) { choice in
                    switch choice {
                    case .original:
                        if canvas !== original {
                            applySheetResult(nil, image: original, source: canvas, feedback: EditFeedbackRecord(engine: "历史"))
                        }
                    case .canvas: break
                    case .revision(let id):
                        if let version = sessionVersions.first(where: { $0.id == id }), version.image !== canvas {
                            applySheetResult(nil, image: version.image, source: canvas, feedback: EditFeedbackRecord(engine: "历史"))
                        }
                    }
                }
            }
        }
        .sheet(item: $editingBlock, onDismiss: {
            editorSheetVisible = false
            wholeImageEditor = false
            initialEditText = nil
            if let review = pendingEditReview {
                pendingEditReview = nil
                if currentImage === review.source { editReview = review }
            } else if let pendingError = pendingErrorMessage {
                pendingErrorMessage = nil
                DispatchQueue.main.async {
                    errorMessage = pendingError
                }
            }
        }) { block in
            if let activeImg = currentImage {
                TextEditSheet(
                    sourceImage: activeImg,
                    sessionOriginal: originalImage ?? activeImg,
                    revisions: $sessionVersions,
                    block: block,
                    aiStore: aiStore,
                    initialText: initialEditText,
                    preferences: AuthManager.shared.availableEditPreferences,
                    inferredScene: EvalSceneTag.inferTextScene(textBlocks.map(\.currentText).joined(separator: "\n")),
                    wholeImageOnly: wholeImageEditor
                ) { newText, editedImage, feedback in
                    applySheetResult(newText, image: editedImage, source: activeImg, block: block, feedback: feedback)
                }
                .onAppear { editorSheetVisible = true }
            }
        }
        .sheet(item: $editReview, onDismiss: {
            if let edit = manualEdit {
                manualEdit = nil
                if currentImage === edit.source {
                    initialEditText = edit.newText
                    editingBlock = edit.block
                }
            }
        }) { review in
            EditReviewSheet(review: review) { outcome, instruction in
                editReview = nil
                EditFeedbackLog.record(review.feedback, as: outcome)
                guard currentImage === review.source else { return }
                if outcome == .confirmed {
                    applyReviewedEdit(review)
                } else if outcome == .manualAdjustment {
                    manualEdit = review
                } else if outcome == .styleMismatch, !instruction.isEmpty {
                    applyTextReplacement(block: review.block, newText: review.newText, style: review.style,
                                         engineMode: .ai, analyzeStyle: review.analyzeStyle,
                                         fallbackProvider: review.fallbackProvider, aiConfig: review.aiConfig,
                                         styleInstruction: instruction)
                }
            }
            .interactiveDismissDisabled()
        }
        .onChange(of: pickedRawImage) { newImage in
            guard let image = newImage else { return }
            runOCR(on: image)
        }
        .onAppear {
            if !didPreload, let pre = preloadImage {
                didPreload = true
                runOCR(on: pre)
            }
        }
        .alert("提示", isPresented: Binding(
            get: { errorMessage != nil && !showTextExtraction },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("确定", role: .cancel) {
                errorMessage = nil
                pendingErrorMessage = nil
            }
        } message: {
            Text(errorMessage ?? "")
        }
        .overlay(alignment: .bottom) {
            if let toast = toastMessage {
                Text(toast)
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Color.black.opacity(0.78), in: Capsule())
                    .padding(.bottom, 96)
                    .transition(.opacity)
            }
        }
    }

    // MARK: - Immersive Darkroom Canvas + Floating Glass Studio Bar

    private var darkroomImageEditSection: some View {
        ZStack(alignment: .bottom) {
            // Deep Darkroom Canvas
            ZStack {
                Color(red: 0.05, green: 0.06, blue: 0.09)

                if let image = currentImage {
                    if showCompareSlider, let orig = originalImage, !editHistory.isEmpty {
                        CompareSliderView(originalImage: orig, editedImage: image)
                            .padding(.bottom, 74)
                    } else {
                        ImageTextEditView(
                            image: image,
                            blocks: visibleTextBlocks,
                            showOverlays: showTextOverlays
                        ) { tappedBlock in
                            HapticFeedback.light()
                            editingBlock = tappedBlock
                        }
                        .padding(.bottom, 74)
                    }
                } else {
                    // Empty Darkroom Invitation
                    VStack(spacing: 18) {
                        ZStack {
                            Circle()
                                .fill(Color.blue.opacity(0.16))
                                .frame(width: 96, height: 96)
                            Image(systemName: "wand.and.stars")
                                .font(.system(size: 40))
                                .foregroundStyle(Color.cyan)
                        }

                        VStack(spacing: 6) {
                            Text("拍照或选图，直接修改图片文字")
                                .font(.headline)
                                .foregroundStyle(Color.white)
                            Text("自动定位图中文字 · 艺术字与双线性融合 · 滑动对比")
                                .font(.caption)
                                .foregroundStyle(Color.white.opacity(0.65))
                        }

                        HStack(spacing: 14) {
                            Button {
                                HapticFeedback.light()
                                openCamera()
                            } label: {
                                Label("拍照识别", systemImage: "camera.fill")
                                    .font(.subheadline)
                                    .fontWeight(.semibold)
                                    .foregroundStyle(Color.white)
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 12)
                                    .background(
                                        LinearGradient(colors: [Color.blue, Color.indigo], startPoint: .leading, endPoint: .trailing),
                                        in: Capsule()
                                    )
                            }

                            Button {
                                HapticFeedback.light()
                                openGallery()
                            } label: {
                                Label("相册选图", systemImage: "photo.on.rectangle")
                                    .font(.subheadline)
                                    .fontWeight(.semibold)
                                    .foregroundStyle(Color.white)
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 12)
                                    .background(Color.white.opacity(0.16), in: Capsule())
                            }
                        }
                        .padding(.top, 4)
                    }
                    .padding(24)
                }

                // Futuristic Laser Scanning Overlay + Cancel button
                if isProcessing {
                    ZStack(alignment: .bottom) {
                        ScanLaserOverlay(statusText: processingHint)
                        if activeEditTask != nil {
                            Button {
                                activeEditTask?.cancel()
                                activeEditTask = nil
                                isProcessing = false
                                showToast("已取消当前处理")
                            } label: {
                                Label("取消处理", systemImage: "xmark.circle.fill")
                                    .font(.caption)
                                    .fontWeight(.semibold)
                                    .foregroundStyle(Color.white)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .background(Color.red.opacity(0.85), in: Capsule())
                            }
                            .padding(.bottom, 92)
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding(.horizontal, 10)
            .padding(.bottom, 8)

            // Floating Frosted Glass Pro Toolbar (only when image is loaded)
            if currentImage != nil {
                VStack(spacing: 6) {
                    ViewThatFits {
                        HStack { imageSubtools }
                        VStack { imageSubtools }
                    }
                    .disabled(isProcessing)

                    if !isProcessing {
                        HStack(spacing: 8) {
                            Text(showCompareSlider ? "左右拖动发光竖线对比原图与修后效果" : (visibleTextBlocks.isEmpty ? "未检测到可编辑文字" : "已识别 \(visibleTextBlocks.count) 处文字 · 点选蓝框改字"))
                                .font(.caption2)
                                .foregroundStyle(Color.white.opacity(0.82))
                            if !showCompareSlider && filteredNoiseCount > 0 {
                                Button {
                                    HapticFeedback.light()
                                    includeFragmentText.toggle()
                                } label: {
                                    Text(includeFragmentText ? "隐藏散碎字(\(filteredNoiseCount))" : "含散碎字(+\(filteredNoiseCount))")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(includeFragmentText ? Color.yellow : Color.cyan)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.55), in: Capsule())
                    }

                    HStack(spacing: 0) {
                        studioBarButton(icon: "photo.badge.plus", title: "换图", enabled: true) {
                            showSourceActionSheet = true
                        }
                        studioBarButton(icon: "crop", title: "裁剪", enabled: !isProcessing) {
                            HapticFeedback.light()
                            showCropSheet = true
                        }
                        studioBarButton(icon: "arrow.uturn.backward", title: "撤销", enabled: !isProcessing && !editHistory.isEmpty) {
                            undoLastEdit()
                        }
                        studioBarButton(
                            icon: "rectangle.split.2x1",
                            title: showCompareSlider ? "退出对比" : "对比",
                            active: showCompareSlider,
                            enabled: !editHistory.isEmpty
                        ) {
                            HapticFeedback.light()
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showCompareSlider.toggle()
                            }
                        }
                        studioBarButton(
                            icon: showTextOverlays ? "viewfinder.circle.fill" : "viewfinder.circle",
                            title: "框显",
                            active: showTextOverlays,
                            enabled: !showCompareSlider
                        ) {
                            HapticFeedback.light()
                            showTextOverlays.toggle()
                        }
                        studioBarButton(icon: "arrow.counterclockwise", title: "还原", enabled: !isProcessing && !editHistory.isEmpty) {
                            restoreOriginalImage()
                        }
                        studioBarButton(icon: "square.and.arrow.down.fill", title: "保存", accent: true, enabled: true) {
                            saveCurrentImageToPhotos()
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .environment(\.colorScheme, .dark)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 16)
                }
            }
        }
    }

    private func studioBarButton(
        icon: String,
        title: String,
        active: Bool = false,
        accent: Bool = false,
        enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold))
                Text(title)
                    .font(.system(size: 10, weight: .medium))
            }
            .foregroundStyle(
                !enabled ? Color.white.opacity(0.30) :
                accent ? Color.cyan :
                active ? Color.yellow : Color.white
            )
            .frame(maxWidth: .infinity)
        }
        .disabled(!enabled)
    }

    @ViewBuilder
    private var imageSubtools: some View {
        Button {
            initialEditText = nil
            wholeImageEditor = true
            editingBlock = RecognizedTextBlock(originalText: "", boundingBox: CGRect(x: 0, y: 0, width: 1, height: 1))
        } label: {
            Label("整图 AI 精修", systemImage: "wand.and.stars")
        }
        .buttonStyle(.borderedProminent)

        Button {
            showTextExtraction = true
        } label: {
            Label("提取文字", systemImage: "text.viewfinder")
        }
        .buttonStyle(.borderedProminent)

        Button {
            showVersionGallery = true
        } label: {
            Label("修改历史", systemImage: "clock.arrow.circlepath")
        }
        .buttonStyle(.borderedProminent)
        .disabled(sessionVersions.isEmpty)

        if evalService.inviteStatus.invited && (!sessionVersions.isEmpty || !editHistory.isEmpty) && originalImage != nil && currentImage != nil {
            Button {
                showWholeContributionSheet = true
            } label: {
                Label("贡献案例", systemImage: "doc.badge.plus")
            }
            .buttonStyle(.borderedProminent)
            .tint(.teal)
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
                        HapticFeedback.success()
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
                VStack(spacing: 12) {
                    Spacer()
                    AIProgressBarView(
                        title: processingHint,
                        estimatedSeconds: 16,
                        onCancel: {
                            activeEditTask?.cancel()
                            activeEditTask = nil
                            isProcessing = false
                            showToast("已取消当前处理")
                        }
                    )
                    .padding(.horizontal, 12)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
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
        .padding(.bottom, 10)
    }

    // MARK: - Actions

    private func openCamera() {
        guard !requestingCameraPermission else { return }
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            errorMessage = "当前设备无法使用相机，可以点「相册选图」导入图片。"
            return
        }

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            showCamera = true
        case .notDetermined:
            requestingCameraPermission = true
            Task { @MainActor in
                let granted = await AVCaptureDevice.requestAccess(for: .video)
                requestingCameraPermission = false
                if granted {
                    showCamera = true
                } else {
                    showCameraPermissionMessage()
                }
            }
        case .denied:
            showCameraPermissionMessage()
        case .restricted:
            errorMessage = "系统限制了相机访问，可以点「相册选图」导入图片。"
        @unknown default:
            errorMessage = "无法确认相机权限，请检查系统设置。"
        }
    }

    private func showCameraPermissionMessage() {
        errorMessage = "请在系统「设置 → 隐私与安全性 → 相机」中允许「拍照识字」使用相机。"
    }

    private func openGallery() {
        guard !requestingCameraPermission else { return }
        showPhotoLibrary = true
    }

    private func runOCR(on image: UIImage) {
        isProcessing = true
        processingHint = "正在激光扫描文字与位置..."
        originalBlocks = []
        textBlocks = []
        recognizedText = ""
        editHistory = []
        sessionVersions = []
        showCompareSlider = false

        Task {
            do {
                let result = try await TextRecognizer.recognize(from: image)
                await MainActor.run {
                    originalImage = result.normalizedImage
                    currentImage = result.normalizedImage
                    originalBlocks = result.blocks
                    textBlocks = result.blocks
                    recognizedText = result.fullText
                    isProcessing = false
                    HapticFeedback.success()
                    if preloadImage == nil {
                        historyStore.save(image: result.normalizedImage, recognizedText: result.fullText, editedCount: 0)
                    }
                }
            } catch {
                await MainActor.run {
                    let upright = image.normalizedUpImage()
                    originalImage = upright
                    currentImage = upright
                    if editorSheetVisible {
                    pendingErrorMessage = error.localizedDescription
                } else {
                    errorMessage = error.localizedDescription
                }
                    isProcessing = false
                }
            }
        }
    }

    @MainActor
    private func applyTextReplacement(
        block: RecognizedTextBlock,
        newText: String,
        style: TextReplacementStyle,
        engineMode: ImageEditEngineMode,
        analyzeStyle: Bool,
        fallbackProvider: AIProviderKind?,
        aiConfig: AIProviderConfig,
        styleInstruction: String = ""
    ) {
        guard !isProcessing, let baseImage = currentImage else { return }
        if engineMode == .ai && newText == block.currentText { return }
        isProcessing = true
        processingHint = engineMode == .local ? "正在融合文字与背景…" : "正在调用 AI 无痕精修..."
        let clock = ContinuousClock()
        let startedAt = clock.now
        var feedback = EditFeedbackRecord(engine: engineMode == .local ? "本地" : "AI")
        if engineMode == .ai {
            feedback.provider = aiConfig.provider.displayName
            feedback.model = aiConfig.imageEditModel
        }
        let editor: ImageTextEditorProtocol = (engineMode == .local)
            ? LocalImageTextEditor()
            : AIImageTextEditor(
                store: aiStore, analyzeStyle: analyzeStyle, fallbackProvider: fallbackProvider,
                configOverride: aiConfig,
                styleInstruction: styleInstruction,
                onModelUsed: { config in
                    feedback.provider = config.provider.displayName
                    feedback.model = config.imageEditModel
                },
                onProgress: { processingHint = $0 }
            )

        activeEditTask?.cancel()
        activeEditTask = Task {
            defer {
                isProcessing = false
                activeEditTask = nil
            }
            func finish(_ image: UIImage, ocr: String) {
                guard currentImage === baseImage, isProcessing else { return }
                let duration = startedAt.duration(to: clock.now).components
                feedback.milliseconds = Int(duration.seconds * 1_000 + duration.attoseconds / 1_000_000_000_000_000)
                feedback.ocr = ocr
                let review = TextEditReview(source: baseImage, candidate: image, block: block, newText: newText,
                                            style: style, analyzeStyle: analyzeStyle, fallbackProvider: fallbackProvider,
                                            aiConfig: aiConfig,
                                            feedback: feedback)
                if editorSheetVisible { pendingEditReview = review } else { editReview = review }
            }
            do {
                let edited = try await editor.replaceText(
                    in: baseImage,
                    target: block,
                    newText: newText,
                    style: style
                )
                finish(edited, ocr: engineMode == .ai ? "matched" : "not_applicable")
            } catch ImageTextEditError.needsTextReview(let candidate) {
                finish(candidate, ocr: "unreadable")
            } catch {
                guard currentImage === baseImage, !Task.isCancelled else { return }
                let duration = startedAt.duration(to: clock.now).components
                feedback.milliseconds = Int(duration.seconds * 1_000 + duration.attoseconds / 1_000_000_000_000_000)
                if let editError = error as? ImageTextEditError, case .textVerificationFailed = editError {
                    feedback.ocr = "mismatch"
                    EditFeedbackLog.record(feedback, as: .wrongText)
                } else {
                    EditFeedbackLog.record(feedback, as: .failed)
                }
                if editorSheetVisible {
                    pendingErrorMessage = error.localizedDescription
                } else {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    @MainActor
    private func applyReviewedEdit(_ review: TextEditReview) {
        guard let index = textBlocks.firstIndex(where: { $0.id == review.block.id }) else { return }
        if !sessionVersions.contains(where: { $0.image === review.candidate }) {
            sessionVersions.append(ImageEditRevision(image: review.candidate, replacement: review.newText,
                                                     instruction: "", feedback: review.feedback, notice: nil))
        }
        editHistory.append((review.source, textBlocks, review.feedback))
        currentImage = review.candidate
        textBlocks[index].currentText = review.newText
        recognizedText = textBlocks.map(\.currentText).joined(separator: "\n")
        HapticFeedback.success()
        showToast("已替换为「\(review.newText)」· 可点「对比」滑动查看")
    }

    private func runAITextAction(_ action: AITextAction) {
        let sourceText = recognizedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sourceText.isEmpty else { return }

        let config = aiStore.activeConfig
        let apiKey = aiStore.apiKey(for: config.provider)

        activeEditTask?.cancel()
        isProcessing = true
        processingHint = "正在使用 \(config.provider.displayName) \(action.rawValue)..."

        activeEditTask = Task {
            defer {
                Task { @MainActor in
                    isProcessing = false
                    activeEditTask = nil
                }
            }
            do {
                let output = try await AIServiceClient.runTextAction(
                    action: action,
                    text: sourceText,
                    config: config,
                    apiKey: apiKey
                )
                try Task.checkCancellation()
                await MainActor.run {
                    recognizedText = output
                    HapticFeedback.success()
                    showToast("已完成\(action.rawValue)")
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    if editorSheetVisible {
                        pendingErrorMessage = error.localizedDescription
                    } else {
                        errorMessage = error.localizedDescription
                    }
                }
            }
        }
    }

    @MainActor
    private func applySheetResult(
        _ replacement: String?, image: UIImage, source: UIImage,
        block: RecognizedTextBlock? = nil, feedback: EditFeedbackRecord
    ) {
        editHistory.append((source, textBlocks, feedback))
        currentImage = image
        showToast("已应用修改")
        if let replacement, let block {
            if let index = textBlocks.firstIndex(where: { $0.id == block.id }) {
                textBlocks[index].currentText = replacement
            }
            recognizedText = textBlocks.map(\.currentText).joined(separator: "\n")
            return
        }

        textBlocks = []
        recognizedText = ""
        isProcessing = true
        processingHint = "正在识别精修结果中的文字…"
        Task { @MainActor in
            let result = try? await TextRecognizer.recognize(from: image)
            guard currentImage === image else { return }
            textBlocks = result?.blocks ?? []
            recognizedText = result?.fullText ?? ""
            isProcessing = false
        }
    }

    @MainActor
    private func undoLastEdit() {
        guard let previous = editHistory.popLast() else { return }
        EditFeedbackLog.record(previous.feedback, as: .undone)
        currentImage = previous.image
        textBlocks = previous.blocks
        recognizedText = textBlocks.map(\.currentText).joined(separator: "\n")
        if editHistory.isEmpty { showCompareSlider = false }
        HapticFeedback.light()
        showToast("已撤销上一步修图")
    }

    @MainActor
    private func restoreOriginalImage() {
        guard let original = originalImage else { return }
        currentImage = original
        textBlocks = originalBlocks
        for edit in editHistory { EditFeedbackLog.record(edit.feedback, as: .undone) }
        editHistory.removeAll()
        showCompareSlider = false
        for idx in textBlocks.indices {
            textBlocks[idx].currentText = textBlocks[idx].originalText
        }
        recognizedText = textBlocks.map(\.currentText).joined(separator: "\n")
        HapticFeedback.medium()
        showToast("已还原为原图")
    }

    private func saveCurrentImageToPhotos() {
        guard let image = currentImage else { return }
        PhotoLibrarySaver.save(image) { result in
            DispatchQueue.main.async {
                switch result {
                case .success:
                    HapticFeedback.success()
                    var revs: [HistoryRevisionInput] = []
                    if let orig = originalImage {
                        revs.append(HistoryRevisionInput(step: 0, title: "初始原图", instruction: "", provider: "", model: "", image: orig))
                    }
                    for (idx, item) in sessionVersions.enumerated() {
                        revs.append(HistoryRevisionInput(
                            step: idx + 1,
                            title: "第 \(idx + 1) 轮 · \(item.operation)",
                            instruction: item.instruction.isEmpty ? (item.replacement ?? "") : item.instruction,
                            provider: item.feedback.provider ?? item.feedback.engine,
                            model: item.feedback.model ?? "",
                            image: item.image
                        ))
                    }
                    historyStore.save(
                        image: image,
                        recognizedText: recognizedText,
                        editedCount: max(editHistory.count, sessionVersions.count),
                        revisions: revs
                    )
                    showToast("已保存到系统相册并收录到作品画廊（含修改历史）")
                case .failure(let error):
                    errorMessage = "保存失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func showToast(_ text: String) {
        withAnimation {
            toastMessage = text
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            withAnimation {
                if toastMessage == text {
                    toastMessage = nil
                }
            }
        }
    }
}

private struct TextEditReview: Identifiable {
    var id: UUID { feedback.id }
    let source: UIImage
    let candidate: UIImage
    let block: RecognizedTextBlock
    let newText: String
    let style: TextReplacementStyle
    let analyzeStyle: Bool
    let fallbackProvider: AIProviderKind?
    let aiConfig: AIProviderConfig
    let feedback: EditFeedbackRecord
}

private struct EditReviewSheet: View {
    let review: TextEditReview
    let onComplete: (EditFeedbackOutcome, String) -> Void
    @State private var original = false
    @State private var adjustingStyle = false
    @State private var instruction = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("预览", selection: $original) {
                        Text("改后").tag(false)
                        Text("原图").tag(true)
                    }
                    .pickerStyle(.segmented)
                    Image(uiImage: cropped(original ? review.source : review.candidate))
                        .resizable().scaledToFit().frame(maxHeight: 290)
                        .frame(maxWidth: .infinity)
                        .background(Color.black.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                    LabeledContent("目标文字", value: review.newText)
                    if review.feedback.ocr == "unreadable" {
                        Text("设备 OCR 读不清目标文字，请核对图片后再应用。")
                            .font(.subheadline)
                    }
                    Button("手动调整") { onComplete(.manualAdjustment, "") }
                    if review.feedback.provider != nil {
                        if adjustingStyle {
                            TextField("希望怎样调整字体、描边或光影", text: $instruction)
                                .textFieldStyle(.roundedBorder)
                            Button("按样式要求再试") {
                                onComplete(.styleMismatch, instruction.trimmingCharacters(in: .whitespacesAndNewlines))
                            }
                            .disabled(instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        } else {
                            Button("样式不匹配") { adjustingStyle = true }
                        }
                    } else {
                        Button("样式不匹配，放弃") { onComplete(.styleMismatch, "") }
                    }
                }
                .padding()
            }
            .navigationTitle("核对改字效果")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("放弃") { onComplete(adjustingStyle ? .styleMismatch : .discarded, "") }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认应用") { onComplete(.confirmed, "") }
                }
            }
        }
    }

    private func cropped(_ image: UIImage) -> UIImage {
        guard let bitmap = image.cgImage else { return image }
        let bounds = CGRect(x: 0, y: 0, width: bitmap.width, height: bitmap.height)
        let line = review.block.rect(in: bounds.size)
        let region = line.insetBy(dx: -line.height * 0.6, dy: -line.height * 0.6).integral.intersection(bounds)
        guard !region.isEmpty, let crop = bitmap.cropping(to: region) else { return image }
        return UIImage(cgImage: crop)
    }
}

// MARK: - Photo Library Saver Helper

enum PhotoLibrarySaver {
    static func save(_ image: UIImage, completion: @escaping (Result<Void, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let png = image.pngData() else {
                completion(.failure(ImageTextEditError.renderingFailed))
                return
            }
            PHPhotoLibrary.shared().performChanges {
                let asset = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = "SnapOCR.png"
                asset.addResource(with: .photo, data: png, options: options)
            } completionHandler: { saved, error in
                completion(saved ? .success(()) : .failure(error ?? ImageTextEditError.renderingFailed))
            }
        }
    }
}

#Preview {
    ContentView()
}
