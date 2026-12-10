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

final class HistoryStore: ObservableObject {
    static let shared = HistoryStore()

    @Published var records: [HistoryRecord] = []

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

        if let data = image.jpegData(compressionQuality: 0.85) {
            try? data.write(to: fileURL, options: .atomic)
        }

        let record = HistoryRecord(
            id: id,
            createdAt: Date(),
            recognizedText: recognizedText,
            editedCount: editedCount,
            imageFilename: filename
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
