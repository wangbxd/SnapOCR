import Combine
import Foundation
import UIKit

enum EditFeedbackOutcome: String, Codable {
    case confirmed, discarded, styleMismatch, manualAdjustment, undone, wrongText, failed
}

struct EditFeedbackRecord: Codable {
    private(set) var id = UUID()
    let engine: String
    var provider: String?
    var model: String?
    var milliseconds = 0
    var ocr = "not_applicable"
    var outcome: EditFeedbackOutcome = .discarded

    var label: String {
        guard let provider, let model else { return engine }
        return "\(provider) · \(model)"
    }
}

@MainActor
enum EditFeedbackLog {
    private static let key = "snapocr.editFeedback.v1"

    private static var records: [EditFeedbackRecord] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([EditFeedbackRecord].self, from: data)) ?? []
    }

    static func record(_ record: EditFeedbackRecord, as outcome: EditFeedbackOutcome) {
        var entry = record
        entry.outcome = outcome
        var items = records.filter { $0.id != entry.id }
        items.append(entry)
        if let data = try? JSONEncoder().encode(Array(items.suffix(200))) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static var summary: String {
        let groups = Dictionary(grouping: records, by: \.label)
        if groups.isEmpty { return "暂无改字反馈。确认、撤销或反馈样式后会计入本机统计。" }
        return groups.keys.sorted().map { label in
            let items = groups[label] ?? []
            let count = items.count
            func total(_ outcome: EditFeedbackOutcome) -> Int { items.filter { $0.outcome == outcome }.count }
            let unclear = items.filter { $0.ocr == "unreadable" }.count
            let seconds = Double(items.reduce(0) { $0 + $1.milliseconds }) / Double(count) / 1000
            return """
            \(label)
            \(count) 次 · 确认 \(total(.confirmed)) · 撤销 \(total(.undone)) · 手动调整 \(total(.manualAdjustment))
            样式不符 \(total(.styleMismatch)) · 文字不符 \(total(.wrongText)) · OCR 未读清 \(unclear)
            放弃 \(total(.discarded)) · 处理失败 \(total(.failed)) · 平均 \(String(format: "%.1f", seconds)) 秒
            """
        }.joined(separator: "\n\n")
    }
}

struct HistoryRevisionSnapshot: Identifiable, Codable, Equatable {
    let id: UUID
    let step: Int
    let title: String
    let instruction: String
    let provider: String
    let model: String
    let imageFilename: String
    let createdAt: Date
}

struct HistoryRevisionInput {
    let step: Int
    let title: String
    let instruction: String
    let provider: String
    let model: String
    let image: UIImage
}

struct HistoryRecord: Identifiable, Codable, Equatable {
    let id: UUID
    let createdAt: Date
    let recognizedText: String
    let editedCount: Int
    let imageFilename: String
    var ownerUserID: String?
    var cloudImagePath: String?
    var folderName: String? = nil
    var revisions: [HistoryRevisionSnapshot]? = nil

    var isSyncedToCloud: Bool {
        cloudImagePath != nil
    }

    var normalizedFolder: String {
        (folderName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var displayFolder: String {
        normalizedFolder.isEmpty ? "默认分组" : normalizedFolder
    }

    var revisionList: [HistoryRevisionSnapshot] {
        revisions ?? []
    }

    var summaryTitle: String {
        let firstLine = recognizedText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first(where: { !$0.isEmpty }) ?? "图片记录"
        return String(firstLine.prefix(18))
    }

    var relativeDateText: String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .short
        return formatter.localizedString(for: createdAt, relativeTo: Date())
    }
}

struct CloudWorkRow: Decodable, Identifiable {
    let id: UUID
    let user_id: String
    let recognized_text: String
    let edited_count: Int
    let image_path: String
    let folder_name: String?
    let created_at: String

    var normalizedFolder: String {
        (folder_name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var displayFolder: String {
        normalizedFolder.isEmpty ? "默认分组" : normalizedFolder
    }

    var title: String {
        let firstLine = recognized_text.split(whereSeparator: { $0.isNewline }).first.map(String.init) ?? "图片记录"
        return String(firstLine.prefix(24))
    }

    var createdAt: Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: created_at) ?? ISO8601DateFormatter().date(from: created_at)
    }
}

final class HistoryStore: ObservableObject {
    static let shared = HistoryStore()

    @Published private var records: [HistoryRecord] = []
    @Published private var cloudWorks: [CloudWorkRow] = []
    @Published var cloudThumbnails: [UUID: UIImage] = [:]
    private var loadingThumbnails: Set<UUID> = []

    func localWorks(for accountID: String?) -> [HistoryRecord] {
        records.filter { $0.ownerUserID == nil || $0.ownerUserID?.lowercased() == accountID?.lowercased() }
    }

    func remoteWorks(for accountID: String?) -> [CloudWorkRow] {
        cloudWorks.filter { $0.user_id.lowercased() == accountID?.lowercased() }
    }

    func remoteFolders(for accountID: String?) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for work in remoteWorks(for: accountID) {
            let folder = work.normalizedFolder
            guard !folder.isEmpty else { continue }
            let key = folder.lowercased()
            if seen.insert(key).inserted {
                result.append(folder)
            }
        }
        return result.sorted()
    }

    func allLocalFolders(for accountID: String?) -> [String] {
        var seen: Set<String> = []
        var named: [String] = []
        var hasDefault = false
        for work in localWorks(for: accountID) {
            let folder = work.normalizedFolder
            if folder.isEmpty {
                hasDefault = true
            } else if seen.insert(folder.lowercased()).inserted {
                named.append(folder)
            }
        }
        var result = named.sorted()
        if hasDefault { result.append("默认分组") }
        return result
    }

    func existingFolderMatch(named input: String, for accountID: String?) -> String? {
        let cleaned = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleaned.isEmpty else { return nil }
        return remoteFolders(for: accountID).first { $0.lowercased() == cleaned }
    }

    @MainActor
    func loadCloudThumbnail(for work: CloudWorkRow) async {
        if cloudThumbnails[work.id] != nil || loadingThumbnails.contains(work.id) { return }
        if let local = records.first(where: { $0.id == work.id }), let img = loadImage(for: local) {
            cloudThumbnails[work.id] = Self.downscaleIfNeeded(img, maxDimension: 320)
            return
        }
        guard let user = AuthManager.shared.currentUser, user.isCloudVerified else { return }
        let userID = user.id.lowercased()
        guard work.user_id.lowercased() == userID else { return }
        loadingThumbnails.insert(work.id)
        defer { loadingThumbnails.remove(work.id) }
        do {
            let data = try await request("/storage/v1/object/authenticated/user-media/\(work.image_path)", userID: userID)
            if let img = UIImage(data: data) {
                cloudThumbnails[work.id] = Self.downscaleIfNeeded(img, maxDimension: 360)
            }
        } catch {
            // Silent fail for individual thumbnail fetch; user can retry via refresh
        }
    }
    @Published var isSyncingCloud: Bool = false
    @Published var cloudSyncStatus: String?

    private let maxRecords = 24
    private let folderName = "SnapOCRHistory"
    private let indexFileName = "history_index.json"

    private var directoryURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = docs.appendingPathComponent(folderName, isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private var indexURL: URL {
        directoryURL.appendingPathComponent(indexFileName)
    }

    private init() {
        loadIndex()
    }

    @MainActor
    func save(
        image: UIImage,
        recognizedText: String,
        editedCount: Int,
        folderName: String? = nil,
        revisions: [HistoryRevisionInput] = []
    ) {
        let id = UUID()
        let filename = "\(id.uuidString).jpg"
        let fileURL = directoryURL.appendingPathComponent(filename)
        let prepared = Self.downscaleIfNeeded(image, maxDimension: 1800)
        guard let data = prepared.jpegData(compressionQuality: 0.82),
              (try? data.write(to: fileURL, options: .atomic)) != nil else { return }

        var savedRevisions: [HistoryRevisionSnapshot] = []
        for rev in revisions.suffix(13) {
            let revID = UUID()
            let revFile = "\(id.uuidString)_rev_\(rev.step)_\(revID.uuidString.prefix(6)).jpg"
            let revURL = directoryURL.appendingPathComponent(revFile)
            let scaled = Self.downscaleIfNeeded(rev.image, maxDimension: 1280)
            if let revData = scaled.jpegData(compressionQuality: 0.78),
               (try? revData.write(to: revURL, options: .atomic)) != nil {
                savedRevisions.append(HistoryRevisionSnapshot(
                    id: revID,
                    step: rev.step,
                    title: rev.title,
                    instruction: rev.instruction,
                    provider: rev.provider,
                    model: rev.model,
                    imageFilename: revFile,
                    createdAt: Date()
                ))
            }
        }

        let cleanedFolder = (folderName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let accountID = AuthManager.shared.currentUser?.id
        records.insert(HistoryRecord(
            id: id, createdAt: Date(), recognizedText: recognizedText, editedCount: editedCount,
            imageFilename: filename, ownerUserID: accountID, cloudImagePath: nil,
            folderName: cleanedFolder.isEmpty ? nil : String(cleanedFolder.prefix(60)),
            revisions: savedRevisions.isEmpty ? nil : savedRevisions
        ), at: 0)
        let overflow = Array(records.filter { $0.ownerUserID?.lowercased() == accountID?.lowercased() }.dropFirst(maxRecords))
        for record in overflow { removeLocalFile(record) }
        persistIndex()
    }

    func loadImage(for record: HistoryRecord) -> UIImage? {
        loadRevisionImage(filename: record.imageFilename)
    }

    func loadRevisionImage(filename: String) -> UIImage? {
        let url = directoryURL.appendingPathComponent(filename)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    @MainActor
    func setLocalFolder(_ ids: Set<UUID>, folderName: String) {
        guard !ids.isEmpty else { return }
        let cleaned = String(folderName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        let stored: String? = (cleaned.isEmpty || cleaned == "默认分组") ? nil : cleaned
        for idx in records.indices where ids.contains(records[idx].id) {
            records[idx].folderName = stored
        }
        persistIndex()
    }

    @MainActor
    func deleteLocal(_ record: HistoryRecord) {
        guard !isSyncingCloud else { return }
        removeLocalFile(record)
        persistIndex()
    }

    @MainActor
    func deleteLocalBatch(_ ids: Set<UUID>) {
        guard !isSyncingCloud, !ids.isEmpty else { return }
        let targets = records.filter { ids.contains($0.id) }
        for target in targets {
            removeLocalFile(target)
        }
        persistIndex()
    }

    private func removeLocalFile(_ record: HistoryRecord) {
        try? FileManager.default.removeItem(at: directoryURL.appendingPathComponent(record.imageFilename))
        for rev in record.revisionList {
            try? FileManager.default.removeItem(at: directoryURL.appendingPathComponent(rev.imageFilename))
        }
        records.removeAll { $0.id == record.id }
    }

    @MainActor
    func handleAccountChange(user: UserProfile?) {
        cloudWorks.removeAll { $0.user_id.lowercased() != user?.id.lowercased() }
        cloudThumbnails = [:]
        loadingThumbnails = []
        cloudSyncStatus = nil
    }

    @MainActor
    func uploadSelected(_ selection: Set<UUID>, folderName: String = "") async {
        let cleanedFolder = String(folderName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        await performCloudAction { userID in
            let selected = self.localWorks(for: userID).filter { selection.contains($0.id) && !$0.isSyncedToCloud }
            var uploaded = 0
            var lastError: String?
            for record in selected {
                guard AuthManager.shared.currentUser?.id.lowercased() == userID else { return "" }
                do {
                    try await self.upload(record, userID: userID, folderName: cleanedFolder)
                    uploaded += 1
                } catch {
                    lastError = error.localizedDescription
                    continue
                }
            }
            let folderSuffix = cleanedFolder.isEmpty ? "" : "（分组：\(cleanedFolder)）"
            if uploaded == selected.count {
                return "已同步 \(uploaded) 项作品\(folderSuffix)。"
            }
            if let lastError, !lastError.isEmpty {
                return "已同步 \(uploaded) 项，\(selected.count - uploaded) 项失败（\(lastError)），本地作品仍可重试。"
            }
            return "已同步 \(uploaded) 项，\(selected.count - uploaded) 项失败，本地作品仍可重试。"
        }
    }

    @MainActor
    func refreshCloudWorks() async {
        await performCloudAction { userID in
            let pageSize = 100
            var works: [CloudWorkRow] = []
            while true {
                let offset = works.count
                let data = try await self.request(
                    "/rest/v1/snapocr_user_works?select=id,user_id,recognized_text,edited_count,image_path,folder_name,created_at&user_id=eq.\(userID)&order=created_at.desc,id.asc&limit=\(pageSize)&offset=\(offset)",
                    userID: userID
                )
                let page = try JSONDecoder().decode([CloudWorkRow].self, from: data)
                works.append(contentsOf: page)
                if page.count < pageSize { break }
            }
            self.cloudWorks = works
            let synced = Dictionary(works.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for index in self.records.indices where self.records[index].ownerUserID?.lowercased() == userID {
                if let remote = synced[self.records[index].id] {
                    self.records[index].cloudImagePath = remote.image_path
                    if self.records[index].normalizedFolder.isEmpty && !remote.normalizedFolder.isEmpty {
                        self.records[index].folderName = remote.normalizedFolder
                    }
                } else {
                    self.records[index].cloudImagePath = nil
                }
            }
            self.persistIndex()
            return "云端共 \(works.count) 项作品。"
        }
    }

    @MainActor
    func download(_ work: CloudWorkRow) async {
        await performCloudAction { userID in
            guard work.user_id.lowercased() == userID else { throw GalleryCloudError.accountChanged }
            let data = try await self.request("/storage/v1/object/authenticated/user-media/\(work.image_path)", userID: userID)
            guard UIImage(data: data) != nil else { throw GalleryCloudError.invalidImage }
            let filename = "\(work.id.uuidString).jpg"
            try data.write(to: self.directoryURL.appendingPathComponent(filename), options: .atomic)
            self.records.removeAll { $0.id == work.id }
            self.records.insert(HistoryRecord(
                id: work.id, createdAt: work.createdAt ?? Date(),
                recognizedText: work.recognized_text, editedCount: work.edited_count, imageFilename: filename,
                ownerUserID: userID, cloudImagePath: work.image_path,
                folderName: work.normalizedFolder.isEmpty ? nil : work.normalizedFolder
            ), at: 0)
            self.persistIndex()
            return "作品已下载到本机。"
        }
    }

    @MainActor
    func deleteCloudFolder(_ displayFolder: String) async {
        await performCloudAction { userID in
            let targets = self.cloudWorks.filter {
                $0.user_id.lowercased() == userID && $0.displayFolder == displayFolder
            }
            guard !targets.isEmpty else { return "该分组下暂无云端作品。" }
            let paths = targets.map(\.image_path).filter { $0.hasPrefix("works/\(userID)/") }
            if !paths.isEmpty {
                let body = try JSONSerialization.data(withJSONObject: ["prefixes": paths])
                _ = try await self.request("/storage/v1/object/user-media", userID: userID, method: "DELETE", body: body)
            }
            let targetIDs = Set(targets.map(\.id))
            for item in targets {
                _ = try await self.request(
                    "/rest/v1/snapocr_user_works?id=eq.\(item.id.uuidString.lowercased())&user_id=eq.\(userID)",
                    userID: userID, method: "DELETE"
                )
            }
            self.cloudWorks.removeAll { targetIDs.contains($0.id) }
            for idx in self.records.indices where targetIDs.contains(self.records[idx].id) {
                self.records[idx].cloudImagePath = nil
            }
            self.persistIndex()
            return "已删除云端分组「\(displayFolder)」下的 \(targets.count) 项作品（本机作品已保留）。"
        }
    }

    @MainActor
    func deleteCloudWork(id: UUID, imagePath: String) async {
        await performCloudAction { userID in
            guard imagePath.hasPrefix("works/\(userID)/") else { throw GalleryCloudError.accountChanged }
            let body = try JSONSerialization.data(withJSONObject: ["prefixes": [imagePath]])
            _ = try await self.request("/storage/v1/object/user-media", userID: userID, method: "DELETE", body: body)
            _ = try await self.request(
                "/rest/v1/snapocr_user_works?id=eq.\(id.uuidString.lowercased())&user_id=eq.\(userID)",
                userID: userID, method: "DELETE"
            )
            self.cloudWorks.removeAll { $0.id == id }
            if let index = self.records.firstIndex(where: { $0.id == id }) {
                self.records[index].cloudImagePath = nil
                self.persistIndex()
            }
            return "已删除云端副本。"
        }
    }

    @MainActor
    private func performCloudAction(_ action: (String) async throws -> String) async {
        guard !isSyncingCloud, let user = AuthManager.shared.currentUser, user.isCloudVerified else { return }
        let userID = user.id.lowercased()
        isSyncingCloud = true
        cloudSyncStatus = nil
        defer { isSyncingCloud = false }
        do {
            let message = try await action(userID)
            if AuthManager.shared.currentUser?.id.lowercased() == userID { cloudSyncStatus = message }
        } catch {
            if AuthManager.shared.currentUser?.id.lowercased() == userID {
                cloudSyncStatus = "操作失败：\(error.localizedDescription)"
            }
        }
    }

    @MainActor
    private func upload(_ record: HistoryRecord, userID: String, folderName: String = "") async throws {
        let id = record.id.uuidString.lowercased()
        let imagePath = "works/\(userID)/\(id).jpg"
        let data = try Data(contentsOf: directoryURL.appendingPathComponent(record.imageFilename))
        _ = try await request(
            "/storage/v1/object/user-media/\(imagePath)", userID: userID, method: "POST",
            body: data, contentType: "image/jpeg", headers: ["x-upsert": "true"]
        )
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let created = iso.string(from: record.createdAt)
        var payload: [String: Any] = [
            "id": id, "user_id": userID, "recognized_text": record.recognizedText,
            "edited_count": record.editedCount, "image_path": imagePath, "created_at": created
        ]
        if !folderName.isEmpty {
            payload["folder_name"] = folderName
        }
        _ = try await request(
            "/rest/v1/snapocr_user_works", userID: userID, method: "POST",
            body: JSONSerialization.data(withJSONObject: payload),
            headers: ["Prefer": "resolution=merge-duplicates,return=minimal"]
        )
        if let index = records.firstIndex(where: { $0.id == record.id }) {
            records[index].ownerUserID = userID
            records[index].cloudImagePath = imagePath
            if !folderName.isEmpty {
                records[index].folderName = folderName
            }
            persistIndex()
        }
        if let img = UIImage(data: data) {
            cloudThumbnails[record.id] = Self.downscaleIfNeeded(img, maxDimension: 360)
        }
        cloudWorks.removeAll { $0.id == record.id }
        cloudWorks.insert(CloudWorkRow(id: record.id, user_id: userID, recognized_text: record.recognizedText,
                                       edited_count: record.editedCount, image_path: imagePath, folder_name: folderName, created_at: created), at: 0)
    }

    private enum GalleryCloudError: LocalizedError {
        case accountChanged, invalidImage, http(Int)

        var errorDescription: String? {
            switch self {
            case .accountChanged: return "账号已切换，请重试。"
            case .invalidImage: return "云端图片无效。"
            case .http(let status): return "云端请求返回 HTTP \(status)。"
            }
        }
    }

    @MainActor
    private func request(
        _ path: String, userID: String, method: String = "GET", body: Data? = nil,
        contentType: String = "application/json", headers: [String: String] = [:]
    ) async throws -> Data {
        let (data, status) = try await AuthManager.shared.authorizedSupabaseRequest(
            path: path, method: method, body: body,
            contentType: body == nil ? nil : contentType, extraHeaders: headers,
            timeout: 35, expectedUserID: userID
        )
        guard AuthManager.shared.currentUser?.id.lowercased() == userID else { throw GalleryCloudError.accountChanged }
        guard (200..<300).contains(status) else { throw GalleryCloudError.http(status) }
        return data
    }

    private static func downscaleIfNeeded(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let maxSide = max(image.size.width, image.size.height)
        guard maxSide > maxDimension else { return image }
        let scale = maxDimension / maxSide
        let newSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        return UIGraphicsImageRenderer(size: newSize, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }

    private func loadIndex() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([HistoryRecord].self, from: data) else {
            return
        }
        records = decoded
    }

    private func persistIndex() {
        if let data = try? JSONEncoder().encode(records) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }
}
