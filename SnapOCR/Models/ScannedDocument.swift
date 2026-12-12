import CoreGraphics
import Foundation

/// 文档分类（「全部」由界面层用 `nil` 表示）。
enum DocumentCategory: String, Codable, CaseIterable, Identifiable {
    case idCard, contract, receipt, note

    var id: String { rawValue }

    var title: String {
        switch self {
        case .idCard: return "证件"
        case .contract: return "合同文件"
        case .receipt: return "票据发票"
        case .note: return "笔记资料"
        }
    }

    var icon: String {
        switch self {
        case .idCard: return "person.text.rectangle"
        case .contract: return "doc.text"
        case .receipt: return "receipt"
        case .note: return "note.text"
        }
    }
}

/// 非破坏性画质增强滤镜，底图始终保留矫正后的原始图像。
enum DocumentFilterMode: String, Codable, CaseIterable, Identifiable {
    case original, enhance, blackAndWhite, grayscale

    var id: String { rawValue }

    var title: String {
        switch self {
        case .original: return "原图"
        case .enhance: return "增亮去阴影"
        case .blackAndWhite: return "黑白打印"
        case .grayscale: return "柔和灰度"
        }
    }

    var icon: String {
        switch self {
        case .original: return "photo"
        case .enhance: return "sun.max"
        case .blackAndWhite: return "circle.lefthalf.filled"
        case .grayscale: return "circle.dotted"
        }
    }
}

/// 常用证件模板，尺寸为真实物理毫米，用于 A4 1:1 拼版。
enum IDCardTemplate: String, Codable, CaseIterable, Identifiable {
    case chinaIDCard, bankCard, driverLicense, passport, hukouBook, businessLicense

    var id: String { rawValue }

    var title: String {
        switch self {
        case .chinaIDCard: return "身份证"
        case .bankCard: return "银行卡 / 社保卡"
        case .driverLicense: return "驾驶证 / 行驶证"
        case .passport: return "护照信息页"
        case .hukouBook: return "户口本"
        case .businessLicense: return "营业执照"
        }
    }

    var icon: String {
        switch self {
        case .chinaIDCard: return "person.crop.rectangle"
        case .bankCard: return "creditcard"
        case .driverLicense: return "car"
        case .passport: return "globe.asia.australia"
        case .hukouBook: return "book.closed"
        case .businessLicense: return "building.2"
        }
    }

    var sideTitles: [String] {
        switch self {
        case .chinaIDCard: return ["人像面", "国徽面"]
        case .bankCard: return ["正面", "反面"]
        case .driverLicense: return ["主页", "副页"]
        case .passport: return ["信息页"]
        case .hukouBook: return ["首页", "个人页"]
        case .businessLicense: return ["正本"]
        }
    }

    /// 物理尺寸（毫米）；`nil` 表示整页自适应 A4 安全边距。
    var sizeMM: CGSize? {
        switch self {
        case .chinaIDCard, .bankCard: return CGSize(width: 85.6, height: 54.0)
        case .driverLicense: return CGSize(width: 88.0, height: 60.0)
        case .passport: return CGSize(width: 125.0, height: 88.0)
        case .hukouBook: return CGSize(width: 143.0, height: 105.0)
        case .businessLicense: return nil
        }
    }

    /// 卡片类圆角（毫米）。
    var cornerRadiusMM: CGFloat {
        switch self {
        case .chinaIDCard, .bankCard: return 3.18
        case .driverLicense: return 2.0
        default: return 0
        }
    }
}

enum WatermarkSize: String, Codable, CaseIterable, Identifiable {
    case small, medium, large

    var id: String { rawValue }

    var title: String {
        switch self {
        case .small: return "小"
        case .medium: return "中"
        case .large: return "大"
        }
    }

    /// 字号占画布宽度的比例。
    var widthRatio: CGFloat {
        switch self {
        case .small: return 0.030
        case .medium: return 0.042
        case .large: return 0.058
        }
    }
}

enum WatermarkColor: String, Codable, CaseIterable, Identifiable {
    case gray, red, blue

    var id: String { rawValue }

    var title: String {
        switch self {
        case .gray: return "经典灰"
        case .red: return "淡红"
        case .blue: return "淡蓝"
        }
    }

    var rgb: (CGFloat, CGFloat, CGFloat) {
        switch self {
        case .gray: return (0.35, 0.35, 0.38)
        case .red: return (0.86, 0.18, 0.20)
        case .blue: return (0.16, 0.36, 0.86)
        }
    }
}

struct WatermarkConfig: Codable, Equatable {
    var enabled: Bool = false
    var text: String = WatermarkConfig.presets[0]
    var appendDate: Bool = true
    var opacity: Double = 0.22
    var size: WatermarkSize = .medium
    var angleDegrees: Double = -30
    var color: WatermarkColor = .gray

    static let presets: [String] = [
        "仅供办理业务使用，他用无效",
        "仅限租房实名核验使用",
        "仅限入职备案使用，复印无效"
    ]

    static var defaultForIDCard: WatermarkConfig {
        var config = WatermarkConfig()
        config.enabled = true
        return config
    }

    /// 实际渲染的水印文案（可附带当日日期）。
    func renderedText(on date: Date = Date()) -> String {
        let base = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let content = base.isEmpty ? WatermarkConfig.presets[0] : base
        guard appendDate else { return content }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd"
        return "\(content) \(formatter.string(from: date))"
    }
}

/// 左上角原点、0~1 归一化的四边形顶点。
struct NormalizedQuad: Codable, Equatable {
    var topLeft: CGPoint
    var topRight: CGPoint
    var bottomRight: CGPoint
    var bottomLeft: CGPoint

    static let full = NormalizedQuad(
        topLeft: CGPoint(x: 0, y: 0), topRight: CGPoint(x: 1, y: 0),
        bottomRight: CGPoint(x: 1, y: 1), bottomLeft: CGPoint(x: 0, y: 1)
    )

    static let inset = NormalizedQuad(
        topLeft: CGPoint(x: 0.08, y: 0.08), topRight: CGPoint(x: 0.92, y: 0.08),
        bottomRight: CGPoint(x: 0.92, y: 0.92), bottomLeft: CGPoint(x: 0.08, y: 0.92)
    )

    var points: [CGPoint] { [topLeft, topRight, bottomRight, bottomLeft] }

    func with(index: Int, point: CGPoint) -> NormalizedQuad {
        var copy = self
        let clamped = CGPoint(x: min(max(point.x, 0), 1), y: min(max(point.y, 0), 1))
        switch index {
        case 0: copy.topLeft = clamped
        case 1: copy.topRight = clamped
        case 2: copy.bottomRight = clamped
        default: copy.bottomLeft = clamped
        }
        return copy
    }
}

struct ScannedPage: Codable, Equatable, Identifiable {
    let id: UUID
    let imageFilename: String
    var filterMode: DocumentFilterMode
    /// 顺时针 90° 的次数（0...3）。
    var quarterTurns: Int = 0
    var ocrText: String?
}

struct ScannedDocument: Codable, Equatable, Identifiable {
    let id: UUID
    var title: String
    var category: DocumentCategory
    var isPinned: Bool = false
    var template: IDCardTemplate?
    var watermark: WatermarkConfig = WatermarkConfig()
    var pages: [ScannedPage]
    let createdAt: Date
    var updatedAt: Date
    var ownerUserID: String?
    var cloudPDFPath: String?
    var cloudCoverPath: String?

    var isSyncedToCloud: Bool { cloudPDFPath != nil }

    var isIDDocument: Bool { category == .idCard }

    var fullOCRText: String {
        pages.compactMap(\.ocrText).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    var isOCRPending: Bool { pages.contains { $0.ocrText == nil } }

    var relativeDateText: String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .short
        return formatter.localizedString(for: updatedAt, relativeTo: Date())
    }

    /// 从 OCR 全文中提取 18 位居民身份证号。
    var detectedIDNumbers: [String] {
        let pattern = "[1-9]\\d{5}(18|19|20)\\d{2}(0[1-9]|1[0-2])(0[1-9]|[12]\\d|3[01])\\d{3}[0-9Xx]"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let text = fullOCRText.replacingOccurrences(of: " ", with: "")
        let range = NSRange(text.startIndex..., in: text)
        var results: [String] = []
        for match in regex.matches(in: text, range: range) {
            if let r = Range(match.range, in: text) {
                let value = String(text[r]).uppercased()
                if !results.contains(value) { results.append(value) }
            }
        }
        return results
    }
}

/// 云端文档元数据行（`snapocr_user_documents`）。
struct CloudDocumentRow: Decodable, Identifiable, Equatable {
    let id: UUID
    let user_id: String
    let title: String
    let category: String
    let page_count: Int
    let has_watermark: Bool
    let pdf_path: String
    let cover_path: String
    let updated_at: String
}
