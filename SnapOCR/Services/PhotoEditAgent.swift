import UIKit
import CoreImage

enum PhotoTool: String, CaseIterable {
    case adjust = "调整", remove = "消除", replace = "替换", background = "换背景", global = "整图精修"

    var usesMask: Bool { self == .remove || self == .replace || self == .background }

    func prompt(_ detail: String) -> String {
        switch self {
        case .remove: return "移除选区内物体和残影，按周围纹理与光线自然补全。" + detail
        case .replace: return "仅替换选区内物体，保持透视、光影与周围一致。目标：" + detail
        case .background: return "保持前景主体和轮廓，仅替换背景为：" + detail
        default: return detail
        }
    }
}

struct PhotoStroke {
    var points: [CGPoint]
    let width: CGFloat
    let erase: Bool
    let lasso: Bool
}

struct PhotoSelection {
    let tint: UIImage
    let area: CGRect
    let valid: Bool

    static func render(_ size: CGSize, _ draw: (CGContext) -> Void) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format).image { draw($0.cgContext) }
    }

    init(size: CGSize, strokes: [PhotoStroke], inverse: Bool) {
        let rect = CGRect(origin: .zero, size: size)
        let image = Self.render(size) { ctx in
            ctx.setFillColor(UIColor.systemPink.cgColor)
            ctx.setStrokeColor(UIColor.systemPink.cgColor)
            if inverse { ctx.fill(rect) }
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            for stroke in strokes {
                let width = min(size.width, size.height) * stroke.width
                let points = stroke.points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
                guard let first = points.first else { continue }
                ctx.setBlendMode(stroke.erase != inverse ? .clear : .normal)
                if stroke.lasso && points.count >= 3 {
                    ctx.addLines(between: points)
                    ctx.closePath()
                    ctx.fillPath()
                } else if points.count < 2 || points.allSatisfy({ $0 == first }) {
                    ctx.fillEllipse(in: CGRect(x: first.x - width/2, y: first.y - width/2, width: width, height: width))
                } else {
                    ctx.setLineWidth(width)
                    ctx.addLines(between: points)
                    ctx.strokePath()
                }
            }
        }
        tint = image
        let w = Int(size.width), h = Int(size.height)
        var alpha = [UInt8](repeating: 0, count: w*h*4)
        alpha.withUnsafeMutableBytes { bytes in
            let ctx = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                bytesPerRow: w*4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            if let cg = image.cgImage { ctx?.draw(cg, in: rect) }
        }
        var left = w, right = -1, top = h, bottom = -1, count = 0
        for y in 0..<h {
            for x in 0..<w where alpha[(y*w+x)*4+3] > 0 {
                left = min(left, x)
                right = max(right, x)
                top = min(top, y)
                bottom = max(bottom, y)
                count += 1
            }
        }
        valid = count > 0 && count < w*h
        let margin = max(32, max(right-left, bottom-top)/3)
        let box = CGRect(x: left, y: top, width: right-left+1, height: bottom-top+1)
        area = inverse || count == 0 ? rect : box.insetBy(dx: -CGFloat(margin), dy: -CGFloat(margin)).intersection(rect)
    }
}

enum PhotoEditAgent {
    static let context = CIContext()

    static func adjusted(_ image: UIImage, brightness: Double, contrast: Double, saturation: Double) -> UIImage {
        guard let input = CIImage(image: image) else { return image }
        let output = input.applyingFilter("CIColorControls", parameters: [
            kCIInputBrightnessKey: brightness, kCIInputContrastKey: contrast, kCIInputSaturationKey: saturation
        ])
        guard let cg = context.createCGImage(output, from: input.extent) else { return image }
        return UIImage(cgImage: cg)
    }

    static func maskModels(_ provider: AIProviderKind) -> [String] {
        switch provider {
        case .openAI: return ["gpt-image-1.5", "gpt-image-1"]
        case .wanx: return ["wanx2.1-imageedit"]
        default: return []
        }
    }

    static func edit(_ image: UIImage, tool: PhotoTool, selection: PhotoSelection?, detail: String,
                     config: AIProviderConfig, key: String) async throws -> UIImage {
        let prompt = tool.prompt(detail)
        if tool == .global {
            return try await AIServiceClient.editWholeImage(image: image, instruction: prompt, config: config, apiKey: key)
        }
        guard tool.usesMask, maskModels(config.provider).contains(config.imageEditModel),
              let selection, selection.valid,
              let crop = image.cgImage?.cropping(to: selection.area),
              let mask = selection.tint.cgImage?.cropping(to: selection.area) else {
            throw Failure("请检查选区和蒙版模型")
        }
        // Pad the cropped context so square model output never stretches the selection.
        let area = selection.area
        let edge = max(512, max(area.width, area.height))
        let square = CGRect(x: 0, y: 0, width: edge, height: edge)
        let target = CGRect(x: floor((edge-area.width)/2), y: floor((edge-area.height)/2),
                            width: area.width, height: area.height)
        let input = PhotoSelection.render(square.size) { ctx in
            ctx.setFillColor(UIColor.black.cgColor)
            ctx.fill(square)
            UIImage(cgImage: crop).draw(in: target)
        }
        let wireMask = PhotoSelection.render(square.size) { ctx in
            ctx.setFillColor(UIColor.white.cgColor)
            ctx.fill(square)
            UIImage(cgImage: mask).draw(in: target, blendMode: .destinationOut, alpha: 1)
            if config.provider == .wanx {
                ctx.setBlendMode(.sourceOut)
                ctx.setFillColor(UIColor.white.cgColor)
                ctx.fill(square)
                ctx.setBlendMode(.destinationOver)
                ctx.setFillColor(UIColor.black.cgColor)
                ctx.fill(square)
            }
        }
        try Task.checkCancellation()
        let result = try await AIServiceClient.editImage(image: input, mask: wireMask,
            prompt: "仅修改指定区域，保留构图及选区外文字，保持方形画幅。" + prompt, config: config, apiKey: key)
        try Task.checkCancellation()
        guard abs(result.size.width/result.size.height - 1) < 0.01 else { throw Failure("返回比例异常，请更换模型") }
        let patch = PhotoSelection.render(area.size) { _ in
            result.draw(in: square.offsetBy(dx: -target.minX, dy: -target.minY))
            UIImage(cgImage: mask).draw(in: CGRect(origin: .zero, size: area.size), blendMode: .destinationIn, alpha: 1)
        }
        return PhotoSelection.render(image.size) { _ in
            image.draw(at: .zero)
            patch.draw(in: area)
        }
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}
