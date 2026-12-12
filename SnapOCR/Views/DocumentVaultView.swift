import SwiftUI
import UIKit

/// 「我的文档与证件扫描」主页面：分类筛选、OCR 全文搜索、文档/证件新建扫描、证件隐私锁与可选云端备份管理。
struct DocumentVaultView: View {
    @ObservedObject private var store = DocumentVaultStore.shared
    @ObservedObject private var lockManager = BiometricLockManager.shared
    @ObservedObject private var authManager = AuthManager.shared

    @State private var selectedCategory: DocumentCategory? = nil
    @State private var searchQuery = ""
    @State private var captureMode: DocumentCaptureMode?
    @State private var showTemplatePicker = false
    @State private var showCloudSheet = false
    @State private var activeDocumentID: UUID?

    @State private var pendingUploadDoc: ScannedDocument?
    @State private var pendingDeleteCloudDoc: ScannedDocument?
    @State private var pendingDeleteLocalDoc: ScannedDocument?

    private var accountID: String? { authManager.currentUser?.id }

    private var filteredDocuments: [ScannedDocument] {
        store.filteredDocuments(for: accountID, category: selectedCategory, query: searchQuery)
    }

    private var isIDCategoryLocked: Bool {
        selectedCategory == .idCard && lockManager.requiresUnlock
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                quickActionsRow
                categoryStrip
                privacyBanner

                if let status = store.cloudStatus {
                    HStack(spacing: 8) {
                        Image(systemName: "icloud")
                            .foregroundStyle(Color.indigo)
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("关闭") { store.cloudStatus = nil }
                            .font(.caption2)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                }

                if isIDCategoryLocked {
                    lockedIDCardView
                } else if filteredDocuments.isEmpty {
                    emptyStateView
                } else {
                    LazyVStack(spacing: 12) {
                        ForEach(filteredDocuments) { document in
                            documentRow(document)
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("我的文档")
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $searchQuery, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索标题或文档内识别文字")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if authManager.currentUser?.isCloudVerified == true {
                    Button {
                        showCloudSheet = true
                    } label: {
                        Image(systemName: "icloud")
                    }
                    .accessibilityLabel("云端文档管理")
                }

                Menu {
                    Button {
                        Task { await lockManager.setLockEnabled(!lockManager.isLockEnabled) }
                    } label: {
                        Label(
                            lockManager.isLockEnabled ? "关闭证件隐私锁" : "开启证件隐私锁（\(lockManager.biometryName)）",
                            systemImage: lockManager.isLockEnabled ? "lock.open" : "lock.shield"
                        )
                    }
                    if lockManager.isLockEnabled && !lockManager.requiresUnlock {
                        Button {
                            lockManager.lockNow()
                        } label: {
                            Label("立即锁定证件", systemImage: "lock")
                        }
                    }
                } label: {
                    Image(systemName: lockManager.isLockEnabled ? "lock.shield.fill" : "lock.shield")
                        .foregroundStyle(lockManager.isLockEnabled ? Color.orange : Color.primary)
                }
            }
        }
        .sheet(item: $captureMode) { mode in
            DocumentCaptureFlowView(
                mode: mode,
                onSaved: { newID in
                    captureMode = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        activeDocumentID = newID
                    }
                },
                onCancel: { captureMode = nil }
            )
        }
        .sheet(isPresented: $showTemplatePicker) {
            IDCardTemplatePickerSheet { template in
                showTemplatePicker = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    captureMode = .idCard(template)
                }
            }
        }
        .sheet(isPresented: $showCloudSheet) {
            CloudDocumentsSheet()
        }
        .navigationDestination(item: $activeDocumentID) { docID in
            DocumentDetailView(documentID: docID)
        }
        .alert("隐私锁提示", isPresented: Binding(
            get: { lockManager.lastError != nil },
            set: { if !$0 { lockManager.lastError = nil } }
        )) {
            Button("知道了", role: .cancel) { lockManager.lastError = nil }
        } message: {
            Text(lockManager.lastError ?? "")
        }
        .alert("敏感证件云端备份提醒", isPresented: Binding(
            get: { pendingUploadDoc != nil },
            set: { if !$0 { pendingUploadDoc = nil } }
        ), presenting: pendingUploadDoc) { doc in
            Button("去详情页加水印") {
                pendingUploadDoc = nil
                activeDocumentID = doc.id
            }
            Button("仍然上传备份", role: .destructive) {
                let id = doc.id
                pendingUploadDoc = nil
                Task { await store.uploadToCloud(id) }
            }
            Button("取消", role: .cancel) { pendingUploadDoc = nil }
        } message: { _ in
            Text("该文档为证件且未开启防盗用水印。建议仅保存在本机沙盒，或先添加斜向水印后再备份至云端。")
        }
        .alert("删除云端副本？", isPresented: Binding(
            get: { pendingDeleteCloudDoc != nil },
            set: { if !$0 { pendingDeleteCloudDoc = nil } }
        ), presenting: pendingDeleteCloudDoc) { doc in
            Button("删除云端副本", role: .destructive) {
                if let pdf = doc.cloudPDFPath, let cover = doc.cloudCoverPath {
                    Task { await store.deleteCloudCopy(id: doc.id, pdfPath: pdf, coverPath: cover) }
                }
                pendingDeleteCloudDoc = nil
            }
            Button("取消", role: .cancel) { pendingDeleteCloudDoc = nil }
        } message: { _ in
            Text("仅删除云端备份，本机文档不受影响。")
        }
        .alert("删除本机文档？", isPresented: Binding(
            get: { pendingDeleteLocalDoc != nil },
            set: { if !$0 { pendingDeleteLocalDoc = nil } }
        ), presenting: pendingDeleteLocalDoc) { doc in
            Button("删除", role: .destructive) {
                store.delete(doc.id)
                pendingDeleteLocalDoc = nil
            }
            Button("取消", role: .cancel) { pendingDeleteLocalDoc = nil }
        } message: { _ in
            Text("删除后本机扫描件无法恢复。")
        }
    }

    // MARK: - Subviews

    private var quickActionsRow: some View {
        HStack(spacing: 12) {
            Button {
                captureMode = .document
            } label: {
                quickActionCard(
                    title: "扫描文档",
                    subtitle: "自动切边 · 多页 PDF",
                    icon: "doc.viewfinder",
                    colors: [Color(red: 0.95, green: 0.52, blue: 0.16), Color(red: 0.98, green: 0.68, blue: 0.24)]
                )
            }
            .buttonStyle(.plain)

            Button {
                showTemplatePicker = true
            } label: {
                quickActionCard(
                    title: "证件 1:1 扫描",
                    subtitle: "A4 拼版 · 防盗水印",
                    icon: "person.text.rectangle",
                    colors: [Color(red: 0.24, green: 0.42, blue: 0.92), Color(red: 0.36, green: 0.58, blue: 0.98)]
                )
            }
            .buttonStyle(.plain)
        }
    }

    private func quickActionCard(title: String, subtitle: String, icon: String, colors: [Color]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.white)
            Spacer(minLength: 4)
            Text(title)
                .font(.headline)
                .foregroundStyle(.white)
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.88))
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 102, alignment: .leading)
        .background(
            LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
    }

    private var categoryStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                categoryChip(title: "全部", icon: "square.grid.2x2", selected: selectedCategory == nil) {
                    selectedCategory = nil
                }
                ForEach(DocumentCategory.allCases) { category in
                    categoryChip(title: category.title, icon: category.icon, selected: selectedCategory == category) {
                        selectedCategory = category
                    }
                }
            }
        }
    }

    private func categoryChip(title: String, icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(selected ? Color.orange : Color(.secondarySystemGroupedBackground), in: Capsule())
                .foregroundStyle(selected ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private var privacyBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.shield.fill")
                .foregroundStyle(Color.teal)
            Text("所有文档与证件默认仅存本机加密沙盒，不会自动上传云端。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var lockedIDCardView: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.fill")
                .font(.system(size: 38))
                .foregroundStyle(Color.orange)
            Text("证件分类已由隐私锁保护")
                .font(.headline)
            Text("使用 \(lockManager.biometryName) 验证身份后即可查看证件文档")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button {
                Task { _ = await lockManager.unlock() }
            } label: {
                Label("解锁查看证件", systemImage: "faceid")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var emptyStateView: some View {
        VStack(spacing: 10) {
            Image(systemName: "doc.text.viewfinder")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text(searchQuery.isEmpty ? "还没有扫描文档" : "未找到匹配的文档")
                .font(.headline)
            Text(searchQuery.isEmpty ? "点击上方「扫描文档」或「证件 1:1 扫描」立即开始整理。" : "试试换个关键词，系统会自动检索标题与文档内 OCR 文字。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
        .padding(.horizontal, 24)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func documentRow(_ document: ScannedDocument) -> some View {
        let locked = document.isIDDocument && lockManager.requiresUnlock
        return Button {
            openDocument(document)
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    if locked {
                        Color(.tertiarySystemFill)
                        Image(systemName: "lock.fill")
                            .font(.title3)
                            .foregroundStyle(Color.orange)
                    } else if let cover = store.coverImage(for: document) {
                        Image(uiImage: cover)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Color(.tertiarySystemFill)
                        Image(systemName: document.category.icon)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 58, height: 76)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        if document.isPinned {
                            Image(systemName: "pin.fill")
                                .font(.caption2)
                                .foregroundStyle(Color.orange)
                        }
                        Text(document.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }

                    HStack(spacing: 6) {
                        Text(document.category.title)
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                            .foregroundStyle(Color.orange)

                        Text(document.template != nil ? "A4 1:1 拼版" : "\(document.pages.count) 页")
                            .font(.caption2)
                            .foregroundStyle(.secondary)

                        if document.watermark.enabled {
                            Label("水印", systemImage: "shield.lefthalf.filled")
                                .font(.caption2)
                                .foregroundStyle(Color.teal)
                        }

                        if document.isSyncedToCloud {
                            Image(systemName: "icloud.fill")
                                .font(.caption2)
                                .foregroundStyle(Color.indigo)
                        }
                    }

                    Text(locked ? "已上锁 · 点击验证查看" : document.relativeDateText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                store.togglePin(document.id)
            } label: {
                Label(document.isPinned ? "取消置顶" : "置顶", systemImage: document.isPinned ? "pin.slash" : "pin")
            }

            if authManager.currentUser?.isCloudVerified == true {
                if document.isSyncedToCloud {
                    Button(role: .destructive) {
                        pendingDeleteCloudDoc = document
                    } label: {
                        Label("删除云端副本", systemImage: "icloud.slash")
                    }
                } else {
                    Button {
                        if document.isIDDocument && !document.watermark.enabled {
                            pendingUploadDoc = document
                        } else {
                            Task { await store.uploadToCloud(document.id) }
                        }
                    } label: {
                        Label("手动备份到云端", systemImage: "icloud.and.arrow.up")
                    }
                }
            }

            Button(role: .destructive) {
                pendingDeleteLocalDoc = document
            } label: {
                Label("删除本机文档", systemImage: "trash")
            }
        }
    }

    private func openDocument(_ document: ScannedDocument) {
        guard document.isIDDocument && lockManager.requiresUnlock else {
            activeDocumentID = document.id
            return
        }
        Task {
            if await lockManager.unlock() {
                activeDocumentID = document.id
            }
        }
    }
}

// MARK: - ID Card Template Picker Sheet

private struct IDCardTemplatePickerSheet: View {
    let onSelect: (IDCardTemplate) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(IDCardTemplate.allCases) { template in
                        Button {
                            onSelect(template)
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: template.icon)
                                    .font(.title3)
                                    .foregroundStyle(Color.blue)
                                    .frame(width: 32)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(template.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(description(for: template))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                } header: {
                    Text("选择证件模板")
                } footer: {
                    Text("严格按国家标准物理毫米尺寸拼合到 A4 画布，导出 PDF 打印即 1:1 复印件效果，默认支持防盗用斜向水印。")
                }
            }
            .navigationTitle("证件 1:1 扫描")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }

    private func description(for template: IDCardTemplate) -> String {
        let sides = template.sideTitles.joined(separator: " + ")
        if let size = template.sizeMM {
            return "\(sides) · \(String(format: "%.1f×%.1f mm", size.width, size.height))"
        }
        return "\(sides) · 整页自适应 A4"
    }
}

// MARK: - Cloud Documents Sheet

private struct CloudDocumentsSheet: View {
    @ObservedObject private var store = DocumentVaultStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var shareURL: URL?

    var body: some View {
        NavigationStack {
            List {
                if let status = store.cloudStatus {
                    Section {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("云端备份列表（\(store.cloudDocuments.count)）") {
                    if store.cloudDocuments.isEmpty {
                        Text("暂无云端备份文档。在文档卡片长按或详情页菜单中手动选择备份。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(store.cloudDocuments) { row in
                            HStack(spacing: 12) {
                                Image(systemName: "doc.richtext.fill")
                                    .font(.title3)
                                    .foregroundStyle(Color.indigo)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(row.title)
                                        .font(.subheadline.weight(.semibold))
                                    HStack(spacing: 6) {
                                        Text("\(row.page_count) 页")
                                        if row.has_watermark { Text("含水印") }
                                    }
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button {
                                    Task {
                                        if let url = await store.downloadCloudPDF(row) {
                                            shareURL = url
                                        }
                                    }
                                } label: {
                                    Image(systemName: "arrow.down.circle")
                                }
                                .buttonStyle(.borderless)
                                .disabled(store.isSyncingCloud)

                                Button(role: .destructive) {
                                    Task {
                                        await store.deleteCloudCopy(id: row.id, pdfPath: row.pdf_path, coverPath: row.cover_path)
                                    }
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                                .disabled(store.isSyncingCloud)
                            }
                        }
                    }
                }
            }
            .navigationTitle("云端文档备份")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await store.refreshCloudDocuments() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(store.isSyncingCloud)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .task {
                await store.refreshCloudDocuments()
            }
            .sheet(isPresented: Binding(
                get: { shareURL != nil },
                set: { if !$0 { shareURL = nil } }
            )) {
                if let shareURL {
                    ActivityShareSheet(items: [shareURL])
                }
            }
        }
    }
}
