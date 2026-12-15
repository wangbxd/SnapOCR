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
    /// Optional per-character Vision normalized boxes parallel to Array(originalText)
    let charBoxes: [CGRect]
    /// Recognition confidence (0...1)
    let confidence: Float
    /// True when the block looks like disconnected/rotated/low-confidence decorative fragment noise
    let isFragmentNoise: Bool

    init(
        id: UUID = UUID(),
        originalText: String,
        currentText: String? = nil,
        boundingBox: CGRect,
        rotationAngle: CGFloat = 0,
        charBoxes: [CGRect] = [],
        confidence: Float = 1.0,
        isFragmentNoise: Bool = false
    ) {
        self.id = id
        self.originalText = originalText
        self.currentText = currentText ?? originalText
        self.boundingBox = boundingBox
        self.rotationAngle = rotationAngle
        self.charBoxes = charBoxes
        self.confidence = confidence
        self.isFragmentNoise = isFragmentNoise
    }

    /// Converts Vision normalized bounding box to UIKit/SwiftUI coordinate space (origin at top-left)
    func rect(in size: CGSize) -> CGRect {
        Self.convertVisionRect(boundingBox, in: size)
    }

    static func convertVisionRect(_ box: CGRect, in size: CGSize) -> CGRect {
        let width = box.width * size.width
        let height = box.height * size.height
        let x = box.minX * size.width
        let y = (1.0 - box.maxY) * size.height
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

enum ReplacementFontWeight: String, CaseIterable, Identifiable {
    case regular = "常规"
    case medium = "中等"
    case semibold = "半粗"
    case bold = "粗体"
    case heavy = "特粗"
    case black = "超粗"

    var id: String { rawValue }

    var uiFontWeight: UIFont.Weight {
        switch self {
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        case .heavy: return .heavy
        case .black: return .black
        }
    }
}

enum ReplacementFontFamily: String, CaseIterable, Identifiable {
    case system = "黑体"
    case rounded = "圆体"
    case serif = "宋体"
    case kaiti = "楷体"
    case handwriting = "手写艺术"
    case poster = "海报粗体"
    case display = "综艺粗体"
    case roundedHeavy = "特粗圆体"
    case blackSans = "特粗黑体"
    case script = "英文花体"
    case retro = "复古衬线"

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
            return firstAvailable(["STSong", "Songti SC", "PingFangSC-Regular", "Georgia"], size: size)
                ?? UIFont.systemFont(ofSize: size, weight: weight)
        case .kaiti:
            return firstAvailable(["STKaiti", "Kaiti SC", "BiauKai", "HiraginoSans-W3"], size: size)
                ?? UIFont.systemFont(ofSize: size, weight: weight)
        case .handwriting:
            return firstAvailable(["MarkerFelt-Wide", "BradleyHandITCTT-Bold", "ChalkboardSE-Bold"], size: size)
                ?? UIFont.systemFont(ofSize: size, weight: .bold)
        case .poster:
            return firstAvailable(["PingFangSC-Semibold", "Arial-BoldMT", "Impact", "HelveticaNeue-CondensedBlack"], size: size)
                ?? UIFont.systemFont(ofSize: size, weight: .heavy)
        case .display:
            return firstAvailable(["PingFangSC-Semibold", "Heiti SC Medium"], size: size)
                ?? UIFont.systemFont(ofSize: size, weight: .black)
        case .roundedHeavy:
            let base = UIFont.systemFont(ofSize: size, weight: .black)
            return base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? base
        case .blackSans:
            return UIFont.systemFont(ofSize: size, weight: .black)
        case .script:
            return firstAvailable(["SnellRoundhand-Bold", "Zapfino", "SavoyeLetPlain"], size: size)
                ?? UIFont.italicSystemFont(ofSize: size)
        case .retro:
            return firstAvailable(["Copperplate-Bold", "Didot-Bold", "BodoniSvtyTwoITCTT-Bold"], size: size)
                ?? UIFont.systemFont(ofSize: size, weight: weight)
        }
    }

    private func firstAvailable(_ names: [String], size: CGFloat) -> UIFont? {
        for name in names {
            if let font = UIFont(name: name, size: size) {
                return font
            }
        }
        return nil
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
    /// Only erase & replace the changed substring when editing part of a line
    var onlyReplaceChangedPart: Bool = true
    /// Multiplier applied to auto-estimated font size (0.6 ... 1.6)
    var fontSizeScale: CGFloat = 1.0
    var fontWeight: ReplacementFontWeight = .semibold
    var fontFamily: ReplacementFontFamily = .system
    var alignment: ReplacementTextAlignment = .center
    /// Letter spacing in points (-4 ... +16)
    var letterSpacing: CGFloat = 0.0
    /// Extra rotation adjustment in degrees (-45 ... +45) added to auto-detected tilt
    var rotationDegrees: CGFloat = 0.0
    /// Italic slant shear factor (-0.35 ... +0.35)
    var italicSkew: CGFloat = 0.0
    /// Optional user-chosen color; nil means auto-sampled foreground color
    var customColor: UIColor? = nil
    /// 2-color artistic gradient fill
    var gradientEnabled: Bool = false
    var gradientEndColor: UIColor = UIColor.systemOrange
    /// Outer text stroke (ideal for bottles, posters, signs, subtitles)
    var strokeEnabled: Bool = false
    var strokeColor: UIColor = .black
    var strokeWidth: CGFloat = 2.0
    /// Subtle realistic drop shadow
    var shadowEnabled: Bool = false
    /// Artistic neon outer glow
    var neonGlowEnabled: Bool = false
    /// Fine-tuning offset in normalized fraction of bounding box size (-0.5 ... 0.5)
    var offsetX: CGFloat = 0.0
    var offsetY: CGFloat = 0.0
    /// Optical softness for natural photo blending (0.0 = sharp digital, 0.35 = natural photo, 1.0 = soft)
    var blendSoftness: CGFloat = 0.35
    /// Slight translucency so text absorbs underlying lighting (0.60 ... 1.0)
    var textOpacity: CGFloat = 0.94
    var autoMatchStyle: Bool = true
}

enum ImageEditEngineMode: String, CaseIterable, Identifiable {
    case local = "本地极速修图"
    case ai = "AI 无痕精修"

    var id: String { rawValue }
}
