import CoreGraphics
import SwiftUI
import UIKit

struct RecognizedTextBlock: Identifiable, Equatable {
    let id: UUID
    let originalText: String
    var currentText: String
    /// Vision normalized bounding box (origin at bottom-left, values in 0...1)
    let boundingBox: CGRect
    /// Auto-detected clockwise rotation angle in radians (UIKit top-left space)
    let rotationAngle: CGFloat

    init(
        id: UUID = UUID(),
        originalText: String,
        currentText: String? = nil,
        boundingBox: CGRect,
        rotationAngle: CGFloat = 0
    ) {
        self.id = id
        self.originalText = originalText
        self.currentText = currentText ?? originalText
        self.boundingBox = boundingBox
        self.rotationAngle = rotationAngle
    }

    /// Converts Vision normalized bounding box to UIKit/SwiftUI coordinate space (origin at top-left)
    func rect(in size: CGSize) -> CGRect {
        let width = boundingBox.width * size.width
        let height = boundingBox.height * size.height
        let x = boundingBox.minX * size.width
        let y = (1.0 - boundingBox.maxY) * size.height
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

enum ReplacementFontWeight: String, CaseIterable, Identifiable {
    case regular = "常规"
    case medium = "中等"
    case semibold = "半粗"
    case bold = "粗体"
    case heavy = "特粗"

    var id: String { rawValue }

    var uiFontWeight: UIFont.Weight {
        switch self {
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        case .heavy: return .heavy
        }
    }
}

enum ReplacementFontFamily: String, CaseIterable, Identifiable {
    case system = "黑体"
    case rounded = "圆体"
    case serif = "宋体"
    case monospaced = "等宽"

    var id: String { rawValue }

    func uiFont(ofSize size: CGFloat, weight: UIFont.Weight) -> UIFont {
        switch self {
        case .system:
            return UIFont.systemFont(ofSize: size, weight: weight)
        case .rounded:
            let base = UIFont.systemFont(ofSize: size, weight: weight)
            if let desc = base.fontDescriptor.withDesign(.rounded) {
                return UIFont(descriptor: desc, size: size)
            }
            return base
        case .serif:
            let serifNames = ["Songti SC", "STSong", "Georgia"]
            for name in serifNames {
                if let font = UIFont(name: name, size: size) {
                    return font
                }
            }
            let base = UIFont.systemFont(ofSize: size, weight: weight)
            if let desc = base.fontDescriptor.withDesign(.serif) {
                return UIFont(descriptor: desc, size: size)
            }
            return base
        case .monospaced:
            return UIFont.monospacedSystemFont(ofSize: size, weight: weight)
        }
    }
}

enum ReplacementTextAlignment: String, CaseIterable, Identifiable {
    case left = "左对齐"
    case center = "居中"
    case right = "右对齐"

    var id: String { rawValue }

    var nsTextAlignment: NSTextAlignment {
        switch self {
        case .left: return .left
        case .center: return .center
        case .right: return .right
        }
    }
}

struct TextReplacementStyle: Equatable {
    /// Multiplier applied to auto-estimated font size (0.6 ... 1.6)
    var fontSizeScale: CGFloat = 1.0
    var fontWeight: ReplacementFontWeight = .semibold
    var fontFamily: ReplacementFontFamily = .system
    var alignment: ReplacementTextAlignment = .center
    /// Letter spacing in points (-4 ... +16)
    var letterSpacing: CGFloat = 0.0
    /// Extra rotation adjustment in degrees (-45 ... +45) added to auto-detected tilt
    var rotationDegrees: CGFloat = 0.0
    /// Optional user-chosen color; nil means auto-sampled foreground color
    var customColor: UIColor? = nil
    /// Outer text stroke (ideal for bottles, posters, signs, subtitles)
    var strokeEnabled: Bool = false
    var strokeColor: UIColor = .black
    var strokeWidth: CGFloat = 2.0
    /// Subtle realistic drop shadow
    var shadowEnabled: Bool = false
    /// Fine-tuning offset in normalized fraction of bounding box size (-0.5 ... 0.5)
    var offsetX: CGFloat = 0.0
    var offsetY: CGFloat = 0.0
    /// Optical softness for natural photo blending (0.0 = sharp digital, 0.35 = natural photo, 1.0 = soft)
    var blendSoftness: CGFloat = 0.35
    /// Slight translucency so text absorbs underlying lighting (0.60 ... 1.0)
    var textOpacity: CGFloat = 0.94
}

enum ImageEditEngineMode: String, CaseIterable, Identifiable {
    case local = "本地极速修图"
    case ai = "AI 无痕精修"

    var id: String { rawValue }
}
