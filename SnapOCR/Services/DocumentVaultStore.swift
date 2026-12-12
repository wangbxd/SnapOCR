import Combine
import Foundation
import UIKit

/// 「我的文档」本机文档库：默认仅保存在应用沙盒，云端备份仅在用户逐份确认后手动触发。
@MainActor
final class DocumentVaultStore: ObservableObject {
    static let shared = DocumentVaultStore()

    @Published private(set) var documents: [ScannedDocument] = []
    @Published private(set) var cloudDocuments: [CloudDocumentRow] = []
    @Published private(set) var coverRevision: [UUID: Int] = [:]
    @Published var isSyncingCloud = false
    @Published var cloudStatus: String?

    private let folderName = "SnapOCRDocuments"
    private let indexFileName = "documents_index.json"
    private let coverFileName = "cover.jpg"
    private let coverCache = NSCache<NSString, UIImage>()
    private var ocrTasks: [UUID: Task<Void, Never>] = [:]

    private init() {
        loadIndex()
        for document in documents where document.isOCRPending {
            scheduleOCR(for: document.id)
        }
    }

    // MARK: - Paths

    var rootURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = docs.appendingPathComponent(folderName, isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private var indexURL: URL { rootURL.appendingPathComponent(indexFileName) }

    func folderURL(for id: UUID) -> URL {
        let dir = rootURL.appendingPathComponent(id.uuidString, isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    // MARK: - Query

    func document(id: UUID) -> ScannedDocument? {
        documents.first { $0.id == id }
    }

    func visibleDocuments(for accountID: String?) -> [ScannedDocument] {
        documents
            .filter { $0.ownerUserID == nil || $0.ownerUserID?.lowercased() == accountID?.lowercased() }
            .sorted { lhs, rhs in
                if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
                return lhs.updatedAt > rhs.updatedAt
            }
    }

    func filteredDocuments(for accountID: String?, category: DocumentCategory?, query: String) -> [ScannedDocument] {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return visibleDocuments(for: accountID).filter { document in
            if let category, document.category != category { return false }
            guard !keyword.isEmpty else { return true }
            return document.title.lowercased().contains(keyword)
                || document.fullOCRText.lowercased().contains(keyword)
        }
    }

    func remoteOnlyDocuments(for accountID: String?) -> [CloudDocumentRow] {
        let localIDs = Set(documents.map(\.id))
        return cloudDocuments.filter { $0.user_id.lowercased() == accountID?.lowercased() && !localIDs.contains($0.id) }
    }

    func coverImage(for document: ScannedDocument) -> UIImage? {
        let revision = coverRevision[document.id] ?? 0
        let key = "\(document.id.uuidString)-\(revision)" as NSString
        if let cached = coverCache.object(forKey: key) { return cached }
        let url = folderURL(for: document.id).appendingPathComponent(coverFileName)
        guard let data = try? Data(contentsOf: url), let image = UIImage(data: data) else { return nil }
        coverCache.setObject(image, forKey: key)
        return image
    }

    func baseImage(for page: ScannedPage, in document: ScannedDocument) -> UIImage? {
        DocumentImageProcessor.loadBase(page, folder: folderURL(for: document.id))
    }

    /// 后台渲染单页（滤镜 + 旋转，可选叠加水印）。
    func renderedPage(_ page: ScannedPage, in document: ScannedDocument, includeWatermark: Bool) async -> UIImage? {
        let folder = folderURL(for: document.id)
        let watermark = document.watermark
        return await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let base = DocumentImageProcessor.loadBase(page, folder: folder) else { return nil }
            let rendered = DocumentImageProcessor.renderPage(base, page: page)
            return includeWatermark ? DocumentImageProcessor.applyWatermark(watermark, to: rendered) : rendered
        }.value
    }

    /// 后台渲染输出页（证件为 A4 拼版）。
    func outputImage(for document: ScannedDocument, index: Int) async -> UIImage? {
        let folder = folderURL(for: document.id)
        return await Task.detached(priority: .userInitiated) {
            DocumentImageProcessor.outputImage(for: document, index: index, folder: folder)
        }.value
    }

    // MARK: - Create & Mutate

    @discardableResult
    func createDocument(images: [UIImage], title: String, category: DocumentCategory, template: IDCardTemplate?) -> ScannedDocument? {
        guard !images.isEmpty else { return nil }
        let id = UUID()
        let folder = folderURL(for: id)
        let pages = images.compactMap { writePage($0, folder: folder, filter: template == nil ? .enhance : .original) }
        guard !pages.isEmpty else {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
        let now = Date()
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let document = ScannedDocument(
            id: id,
            title: trimmed.isEmpty ? Self.defaultTitle(category: category, template: template) : String(trimmed.prefix(80)),
            category: category,
            template: template,
            watermark: template != nil ? .defaultForIDCard : WatermarkConfig(),
            pages: pages,
            createdAt: now,
            updatedAt: now,
            ownerUserID: AuthManager.shared.currentUser?.id
        )
        documents.insert(document, at: 0)
        persistIndex()
        refreshCover(for: id)
        scheduleOCR(for: id)
        return document
    }

    static func defaultTitle(category: DocumentCategory, template: IDCardTemplate?) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "MM-dd HH:mm"
        let prefix = template?.title ?? category.title
        return "\(prefix) \(formatter.string(from: Date()))"
    }

    private func writePage(_ image: UIImage, folder: URL, filter: DocumentFilterMode) -> ScannedPage? {
        let pageID = UUID()
        let filename = "page_\(pageID.uuidString).jpg"
        let prepared = DocumentImageProcessor.downscaled(image.normalizedUpImage(), maxDimension: DocumentImageProcessor.maxStoredDimension)
        guard let data = prepared.jpegData(compressionQuality: 0.9),
              (try? data.write(to: folder.appendingPathComponent(filename), options: .atomic)) != nil else {
            return nil
        }
        return ScannedPage(id: pageID, imageFilename: filename, filterMode: filter)
    }

    private func mutate(_ id: UUID, refreshCover: Bool = false, _ transform: (inout ScannedDocument) -> Void) {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return }
        var document = documents[index]
        transform(&document)
        document.updatedAt = Date()
        documents[index] = document
        persistIndex()
        if refreshCover { self.refreshCover(for: id) }
    }

    func rename(_ id: UUID, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        mutate(id) { $0.title = String(trimmed.prefix(80)) }
    }

    func setCategory(_ id: UUID, to category: DocumentCategory) {
        mutate(id) { $0.category = category }
    }

    func togglePin(_ id: UUID) {
        mutate(id) { $0.isPinned.toggle() }
    }

    func setFilter(_ mode: DocumentFilterMode, pageID: UUID, in id: UUID) {
        mutate(id, refreshCover: true) { document in
            if let index = document.pages.firstIndex(where: { $0.id == pageID }) {
                document.pages[index].filterMode = mode
            }
        }
    }

    func applyFilterToAll(_ mode: DocumentFilterMode, in id: UUID) {
        mutate(id, refreshCover: true) { document in
            for index in document.pages.indices { document.pages[index].filterMode = mode }
        }
    }

    func rotate(pageID: UUID, in id: UUID) {
        mutate(id, refreshCover: true) { document in
            if let index = document.pages.firstIndex(where: { $0.id == pageID }) {
                document.pages[index].quarterTurns = (document.pages[index].quarterTurns + 1) % 4
                document.pages[index].ocrText = nil
            }
        }
        scheduleOCR(for: id)
    }

    func movePages(in id: UUID, from source: IndexSet, to destination: Int) {
        mutate(id, refreshCover: true) { $0.pages.move(fromOffsets: source, toOffset: destination) }
    }

    func deletePages(in id: UUID, at offsets: IndexSet) {
        guard let document = self.document(id: id) else { return }
        if offsets.count >= document.pages.count {
            delete(id)
            return
        }
        let folder = folderURL(for: id)
        for index in offsets where document.pages.indices.contains(index) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(document.pages[index].imageFilename))
        }
        mutate(id, refreshCover: true) { $0.pages.remove(atOffsets: offsets) }
    }

    func addPages(_ images: [UIImage], to id: UUID) {
        guard let document = self.document(id: id), document.template == nil else { return }
        let folder = folderURL(for: id)
        let filter = document.pages.last?.filterMode ?? .enhance
        let newPages = images.compactMap { writePage($0, folder: folder, filter: filter) }
        guard !newPages.isEmpty else { return }
        mutate(id) { $0.pages.append(contentsOf: newPages) }
        scheduleOCR(for: id)
    }

    func setWatermark(_ config: WatermarkConfig, in id: UUID) {
        mutate(id, refreshCover: true) { $0.watermark = config }
    }

    func delete(_ id: UUID) {
        ocrTasks[id]?.cancel()
        ocrTasks[id] = nil
        try? FileManager.default.removeItem(at: rootURL.appendingPathComponent(id.uuidString, isDirectory: true))
        documents.removeAll { $0.id == id }
        coverRevision[id] = nil
        persistIndex()
    }

    private func refreshCover(for id: UUID) {
        guard let document = self.document(id: id) else { return }
        let folder = folderURL(for: id)
        let coverURL = folder.appendingPathComponent(coverFileName)
        Task { [weak self] in
            let data = await Task.detached(priority: .utility) {
                DocumentImageProcessor.makeCoverData(for: document, folder: folder)
            }.value
            guard let self, let data else { return }
            try? data.write(to: coverURL, options: .atomic)
            self.coverRevision[id, default: 0] += 1
        }
    }

    // MARK: - Background OCR Index

    private func scheduleOCR(for id: UUID) {
        guard ocrTasks[id] == nil else { return }
        ocrTasks[id] = Task { [weak self] in
            await self?.runOCR(for: id)
            self?.ocrTasks[id] = nil
            if let pending = self?.document(id: id)?.isOCRPending, pending {
                self?.scheduleOCR(for: id)
            }
        }
    }

    private func runOCR(for id: UUID) async {
        guard let document = self.document(id: id) else { return }
        let folder = folderURL(for: id)
        for page in document.pages where page.ocrText == nil {
            if Task.isCancelled { return }
            let upright = await Task.detached(priority: .utility) { () -> UIImage? in
                guard let base = DocumentImageProcessor.loadBase(page, folder: folder) else { return nil }
                return DocumentImageProcessor.rotated(base, quarterTurns: page.quarterTurns)
            }.value
            var text = ""
            if let upright {
                text = (try? await TextRecognizer.recognize(from: upright, forVerification: true).fullText) ?? ""
            }
            guard let docIndex = documents.firstIndex(where: { $0.id == id }),
                  let pageIndex = documents[docIndex].pages.firstIndex(where: { $0.id == page.id }),
                  documents[docIndex].pages[pageIndex].quarterTurns == page.quarterTurns else { continue }
            documents[docIndex].pages[pageIndex].ocrText = text
            persistIndex()
        }
    }

    // MARK: - Export

    func exportPDF(for document: ScannedDocument) async throws -> URL {
        let folder = folderURL(for: document.id)
        let data = await Task.detached(priority: .userInitiated) {
            DocumentImageProcessor.makePDF(for: document, folder: folder)
        }.value
        let exportDir = FileManager.default.temporaryDirectory.appendingPathComponent("SnapOCRExports", isDirectory: true)
        try? FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)
        let url = exportDir.appendingPathComponent("\(Self.safeFilename(document.title)).pdf")
        try data.write(to: url, options: .atomic)
        return url
    }

    /// 逐页渲染并保存到系统相册，返回成功张数。
    func saveToPhotoAlbum(_ document: ScannedDocument) async -> Int {
        let count = DocumentImageProcessor.outputPageCount(for: document)
        var saved = 0
        for index in 0..<count {
            guard let image = await outputImage(for: document, index: index) else { continue }
            UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
            saved += 1
        }
        return saved
    }

    static func safeFilename(_ title: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\?%*|\"<>:")
        let cleaned = title.components(separatedBy: invalid).joined(separator: "_").trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "SnapOCR 文档" : String(cleaned.prefix(60))
    }

    // MARK: - Optional Manual Cloud Backup

    func handleAccountChange(user: UserProfile?) {
        cloudDocuments.removeAll { $0.user_id.lowercased() != user?.id.lowercased() }
        cloudStatus = nil
    }

    /// 云端账号注销成功后清除本机文档上的云端引用（本机文件保留）。
    func clearCloudReferences(for userID: String) {
        for index in documents.indices where documents[index].ownerUserID?.lowercased() == userID.lowercased() {
            documents[index].cloudPDFPath = nil
            documents[index].cloudCoverPath = nil
        }
        cloudDocuments.removeAll()
        persistIndex()
    }

    func refreshCloudDocuments() async {
        await performCloudAction { userID in
            let data = try await self.request(
                "/rest/v1/snapocr_user_documents?select=id,user_id,title,category,page_count,has_watermark,pdf_path,cover_path,updated_at&user_id=eq.\(userID)&order=updated_at.desc&limit=200",
                userID: userID
            )
            let rows = try JSONDecoder().decode([CloudDocumentRow].self, from: data)
            self.cloudDocuments = rows
            let synced = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for index in self.documents.indices where self.documents[index].ownerUserID?.lowercased() == userID {
                let row = synced[self.documents[index].id]
                self.documents[index].cloudPDFPath = row?.pdf_path
                self.documents[index].cloudCoverPath = row?.cover_path
            }
            self.persistIndex()
            return "云端共 \(rows.count) 份文档备份。"
        }
    }

    func uploadToCloud(_ id: UUID) async {
        await performCloudAction { userID in
            guard let document = self.document(id: id) else { throw DocumentCloudError.missing }
            let lowerID = id.uuidString.lowercased()
            let pdfPath = "docs/\(userID)/\(lowerID).pdf"
            let coverPath = "docs/\(userID)/\(lowerID)_cover.jpg"
            let folder = self.folderURL(for: id)
            let pdfData = await Task.detached(priority: .userInitiated) {
                DocumentImageProcessor.makePDF(for: document, folder: folder)
            }.value
            guard pdfData.count <= 10 * 1024 * 1024 else { throw DocumentCloudError.tooLarge }
            let coverData = (try? Data(contentsOf: folder.appendingPathComponent(self.coverFileName)))
                ?? DocumentImageProcessor.makeCoverData(for: document, folder: folder)
            guard let coverData else { throw DocumentCloudError.missing }

            _ = try await self.request(
                "/storage/v1/object/user-documents/\(pdfPath)", userID: userID, method: "POST",
                body: pdfData, contentType: "application/pdf", headers: ["x-upsert": "true"]
            )
            _ = try await self.request(
                "/storage/v1/object/user-documents/\(coverPath)", userID: userID, method: "POST",
                body: coverData, contentType: "image/jpeg", headers: ["x-upsert": "true"]
            )
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let payload: [String: Any] = [
                "id": lowerID,
                "user_id": userID,
                "title": String(document.title.prefix(80)),
                "category": document.category.rawValue,
                "page_count": max(1, DocumentImageProcessor.outputPageCount(for: document)),
                "ocr_text": String(document.fullOCRText.prefix(20000)),
                "has_watermark": document.watermark.enabled,
                "pdf_path": pdfPath,
                "cover_path": coverPath,
                "created_at": iso.string(from: document.createdAt),
                "updated_at": iso.string(from: Date())
            ]
            _ = try await self.request(
                "/rest/v1/snapocr_user_documents", userID: userID, method: "POST",
                body: JSONSerialization.data(withJSONObject: payload),
                headers: ["Prefer": "resolution=merge-duplicates,return=minimal"]
            )
            if let index = self.documents.firstIndex(where: { $0.id == id }) {
                self.documents[index].ownerUserID = userID
                self.documents[index].cloudPDFPath = pdfPath
                self.documents[index].cloudCoverPath = coverPath
                self.persistIndex()
            }
            return "「\(document.title)」已备份到云端。"
        }
        await refreshCloudListSilently()
    }

    func deleteCloudCopy(id: UUID, pdfPath: String, coverPath: String) async {
        await performCloudAction { userID in
            let prefix = "docs/\(userID)/"
            guard pdfPath.hasPrefix(prefix), coverPath.hasPrefix(prefix) else { throw DocumentCloudError.accountChanged }
            let body = try JSONSerialization.data(withJSONObject: ["prefixes": [pdfPath, coverPath]])
            _ = try await self.request("/storage/v1/object/user-documents", userID: userID, method: "DELETE", body: body)
            _ = try await self.request(
                "/rest/v1/snapocr_user_documents?id=eq.\(id.uuidString.lowercased())&user_id=eq.\(userID)",
                userID: userID, method: "DELETE"
            )
            self.cloudDocuments.removeAll { $0.id == id }
            if let index = self.documents.firstIndex(where: { $0.id == id }) {
                self.documents[index].cloudPDFPath = nil
                self.documents[index].cloudCoverPath = nil
                self.persistIndex()
            }
            return "已删除云端副本，本机文档保留。"
        }
    }

    /// 下载云端 PDF 到临时目录以便分享或查看。
    func downloadCloudPDF(_ row: CloudDocumentRow) async -> URL? {
        var result: URL?
        await performCloudAction { userID in
            guard row.user_id.lowercased() == userID else { throw DocumentCloudError.accountChanged }
            let data = try await self.request("/storage/v1/object/authenticated/user-documents/\(row.pdf_path)", userID: userID)
            let exportDir = FileManager.default.temporaryDirectory.appendingPathComponent("SnapOCRExports", isDirectory: true)
            try? FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)
            let url = exportDir.appendingPathComponent("\(Self.safeFilename(row.title)).pdf")
            try data.write(to: url, options: .atomic)
            result = url
            return "已下载云端 PDF。"
        }
        return result
    }

    private func refreshCloudListSilently() async {
        let status = cloudStatus
        await refreshCloudDocuments()
        if let status { cloudStatus = status }
    }

    private func performCloudAction(_ action: (String) async throws -> String) async {
        guard !isSyncingCloud, let user = AuthManager.shared.currentUser, user.isCloudVerified else {
            if AuthManager.shared.currentUser?.isCloudVerified != true { cloudStatus = "请先登录云端账号。" }
            return
        }
        let userID = user.id.lowercased()
        isSyncingCloud = true
        cloudStatus = nil
        defer { isSyncingCloud = false }
        do {
            let message = try await action(userID)
            if AuthManager.shared.currentUser?.id.lowercased() == userID { cloudStatus = message }
        } catch {
            if AuthManager.shared.currentUser?.id.lowercased() == userID {
                cloudStatus = "操作失败：\(error.localizedDescription)"
            }
        }
    }

    private enum DocumentCloudError: LocalizedError {
        case accountChanged, missing, tooLarge, http(Int)

        var errorDescription: String? {
            switch self {
            case .accountChanged: return "账号已切换，请重试。"
            case .missing: return "本机文档文件缺失。"
            case .tooLarge: return "PDF 超过 10 MB，请删减页数或改用黑白打印滤镜后重试。"
            case .http(let status): return "云端请求返回 HTTP \(status)。"
            }
        }
    }

    private func request(
        _ path: String, userID: String, method: String = "GET", body: Data? = nil,
        contentType: String = "application/json", headers: [String: String] = [:]
    ) async throws -> Data {
        let (data, status) = try await AuthManager.shared.authorizedSupabaseRequest(
            path: path, method: method, body: body,
            contentType: body == nil ? nil : contentType, extraHeaders: headers,
            timeout: 60, expectedUserID: userID
        )
        guard AuthManager.shared.currentUser?.id.lowercased() == userID else { throw DocumentCloudError.accountChanged }
        guard (200..<300).contains(status) else { throw DocumentCloudError.http(status) }
        return data
    }

    // MARK: - Persistence

    private func loadIndex() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([ScannedDocument].self, from: data) else { return }
        documents = decoded
    }

    private func persistIndex() {
        if let data = try? JSONEncoder().encode(documents) {
            try? data.write(to: indexURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }
}
