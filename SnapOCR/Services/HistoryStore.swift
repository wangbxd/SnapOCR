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

struct HistoryRecord: Identifiable, Codable, Equatable {
    let id: UUID
    let createdAt: Date
    let recognizedText: String
    let editedCount: Int
    let imageFilename: String
    var ownerUserID: String?
    var cloudImagePath: String?

    var isSyncedToCloud: Bool {
        cloudImagePath != nil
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

private struct CloudWorkRow: Codable {
    let id: UUID
    let user_id: String
    let recognized_text: String
    let edited_count: Int
    let image_path: String
    let created_at: String
}

final class HistoryStore: ObservableObject {
    static let shared = HistoryStore()

    @Published var records: [HistoryRecord] = []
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

    func save(image: UIImage, recognizedText: String, editedCount: Int) {
        let id = UUID()
        let filename = "\(id.uuidString).jpg"
        let fileURL = directoryURL.appendingPathComponent(filename)

        let prepared = Self.downscaleIfNeeded(image, maxDimension: 1800)
        let jpegData = prepared.jpegData(compressionQuality: 0.82)
        if let data = jpegData {
            try? data.write(to: fileURL, options: .atomic)
        }

        let activeUser = AuthManager.shared.currentUser
        let record = HistoryRecord(
            id: id,
            createdAt: Date(),
            recognizedText: recognizedText,
            editedCount: editedCount,
            imageFilename: filename,
            ownerUserID: activeUser?.id,
            cloudImagePath: nil
        )

        DispatchQueue.main.async {
            self.records.insert(record, at: 0)
            if self.records.count > self.maxRecords {
                let overflow = self.records.suffix(from: self.maxRecords)
                for old in overflow {
                    let oldURL = self.directoryURL.appendingPathComponent(old.imageFilename)
                    try? FileManager.default.removeItem(at: oldURL)
                }
                self.records = Array(self.records.prefix(self.maxRecords))
            }
            self.persistIndex()

            if let user = activeUser, user.isCloudVerified, AuthManager.shared.backendMode == .supabaseCloud, let data = jpegData {
                Task { @MainActor in
                    await self.uploadRecordToCloud(record, imageData: data, user: user)
                }
            }
        }
    }

    func loadImage(for record: HistoryRecord) -> UIImage? {
        let url = directoryURL.appendingPathComponent(record.imageFilename)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    func delete(_ record: HistoryRecord) {
        let url = directoryURL.appendingPathComponent(record.imageFilename)
        try? FileManager.default.removeItem(at: url)
        DispatchQueue.main.async {
            self.records.removeAll { $0.id == record.id }
            self.persistIndex()
        }
        if let cloudPath = record.cloudImagePath,
           let user = AuthManager.shared.currentUser,
           user.isCloudVerified,
           AuthManager.shared.backendMode == .supabaseCloud {
            Task { @MainActor in
                await self.deleteRecordFromCloud(id: record.id, imagePath: cloudPath)
            }
        }
    }

    func clearAll() {
        for rec in records {
            let url = directoryURL.appendingPathComponent(rec.imageFilename)
            try? FileManager.default.removeItem(at: url)
        }
        DispatchQueue.main.async {
            self.records.removeAll()
            self.persistIndex()
        }
    }

    @MainActor
    func handleAccountChange(user: UserProfile?) async {
        guard let user, user.isCloudVerified, AuthManager.shared.backendMode == .supabaseCloud else {
            // Remove cloud-owned records on sign-out, keeping pure guest local records
            let toRemove = records.filter { $0.ownerUserID != nil }
            for rec in toRemove {
                let url = directoryURL.appendingPathComponent(rec.imageFilename)
                try? FileManager.default.removeItem(at: url)
            }
            records.removeAll { $0.ownerUserID != nil }
            cloudSyncStatus = nil
            persistIndex()
            return
        }
        await syncWithCloud()
    }

    @MainActor
    func syncWithCloud() async {
        guard !isSyncingCloud else { return }
        guard let user = AuthManager.shared.currentUser,
              user.isCloudVerified,
              AuthManager.shared.backendMode == .supabaseCloud else {
            return
        }

        isSyncingCloud = true
        defer { isSyncingCloud = false }

        // 1. Push any local unsynced records belonging to this user or guest session
        let unsynced = records.filter { !$0.isSyncedToCloud && ($0.ownerUserID == nil || $0.ownerUserID == user.id) }
        for rec in unsynced {
            let url = directoryURL.appendingPathComponent(rec.imageFilename)
            if let data = try? Data(contentsOf: url) {
                await uploadRecordToCloud(rec, imageData: data, user: user)
            }
        }

        // 2. Fetch latest cloud works for this user
        do {
            let (data, status) = try await AuthManager.shared.authorizedSupabaseRequest(
                path: "/rest/v1/snapocr_user_works?select=id,user_id,recognized_text,edited_count,image_path,created_at&order=created_at.desc&limit=\(maxRecords)",
                method: "GET",
                timeout: 25
            )
            guard (200..<300).contains(status) else {
                cloudSyncStatus = "云端画廊暂不可用（HTTP \(status)）"
                return
            }

            let rows = try JSONDecoder().decode([CloudWorkRow].self, from: data)
            let isoFormatter = ISO8601DateFormatter()
            isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let isoFallback = ISO8601DateFormatter()

            var mergedByID: [UUID: HistoryRecord] = [:]
            for existing in records where existing.ownerUserID == nil || existing.ownerUserID == user.id {
                mergedByID[existing.id] = existing
            }

            for row in rows {
                let filename = "\(row.id.uuidString).jpg"
                let localURL = directoryURL.appendingPathComponent(filename)
                if !FileManager.default.fileExists(atPath: localURL.path) {
                    if let (imgData, imgStatus) = try? await AuthManager.shared.authorizedSupabaseRequest(
                        path: "/storage/v1/object/authenticated/user-media/\(row.image_path)",
                        method: "GET",
                        timeout: 25
                    ), (200..<300).contains(imgStatus), !imgData.isEmpty {
                        try? imgData.write(to: localURL, options: .atomic)
                    }
                }
                let created = isoFormatter.date(from: row.created_at) ?? isoFallback.date(from: row.created_at) ?? Date()
                mergedByID[row.id] = HistoryRecord(
                    id: row.id,
                    createdAt: created,
                    recognizedText: row.recognized_text,
                    editedCount: row.edited_count,
                    imageFilename: filename,
                    ownerUserID: row.user_id,
                    cloudImagePath: row.image_path
                )
            }

            let sorted = mergedByID.values.sorted { $0.createdAt > $1.createdAt }
            records = Array(sorted.prefix(maxRecords))
            persistIndex()
            cloudSyncStatus = nil
        } catch {
            cloudSyncStatus = "云端同步失败，已保留本地记录。"
        }
    }

    @MainActor
    private func uploadRecordToCloud(_ record: HistoryRecord, imageData: Data, user: UserProfile) async {
        let uidLower = user.id.lowercased()
        let idLower = record.id.uuidString.lowercased()
        let imagePath = "works/\(uidLower)/\(idLower).jpg"

        do {
            let (_, uploadStatus) = try await AuthManager.shared.authorizedSupabaseRequest(
                path: "/storage/v1/object/user-media/\(imagePath)",
                method: "POST",
                body: imageData,
                contentType: "image/jpeg",
                extraHeaders: ["x-upsert": "true"],
                timeout: 35
            )
            guard (200..<300).contains(uploadStatus) else { return }

            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let payload: [String: Any] = [
                "id": idLower,
                "user_id": uidLower,
                "recognized_text": record.recognizedText,
                "edited_count": record.editedCount,
                "image_path": imagePath,
                "created_at": iso.string(from: record.createdAt)
            ]
            let body = try JSONSerialization.data(withJSONObject: payload)
            let (_, insertStatus) = try await AuthManager.shared.authorizedSupabaseRequest(
                path: "/rest/v1/snapocr_user_works",
                method: "POST",
                body: body,
                contentType: "application/json",
                extraHeaders: ["Prefer": "resolution=merge-duplicates,return=minimal"],
                timeout: 20
            )
            guard (200..<300).contains(insertStatus) else { return }

            if let idx = records.firstIndex(where: { $0.id == record.id }) {
                records[idx].ownerUserID = user.id
                records[idx].cloudImagePath = imagePath
                persistIndex()
            }
        } catch {
            // Keep local copy; will retry on next sync
        }
    }

    @MainActor
    private func deleteRecordFromCloud(id: UUID, imagePath: String) async {
        let idLower = id.uuidString.lowercased()
        _ = try? await AuthManager.shared.authorizedSupabaseRequest(
            path: "/rest/v1/snapocr_user_works?id=eq.\(idLower)",
            method: "DELETE",
            timeout: 20
        )
        _ = try? await AuthManager.shared.authorizedSupabaseRequest(
            path: "/storage/v1/object/user-media/\(imagePath)",
            method: "DELETE",
            timeout: 20
        )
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
