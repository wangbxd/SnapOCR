import UIKit
import CoreImage

enum PhotoTool: String, CaseIterable {
    case heal = "消除笔", remove = "AI 消除", text = "一键消字", clone = "克隆"
    case caption = "文字", frame = "画布", filters = "滤镜"
    case mosaic = "马赛克", ink = "涂鸦笔", adjust = "调整", replace = "替换", background = "换背景", global = "整图精修"

    var localBrush: Bool { [.heal, .text, .clone, .mosaic, .ink].contains(self) }
    var eraserGroup: Bool { [.heal, .remove, .text, .clone].contains(self) }
    var symbol: String {
        switch self {
        case .caption: return "textformat"
        case .frame: return "rectangle.inset.filled"
        case .filters: return "camera.filters"
        case .heal: return "eraser"
        case .remove: return "wand.and.stars"
        case .text: return "text.viewfinder"
        case .clone: return "square.on.square"
        case .mosaic: return "square.grid.3x3.fill"
        case .ink: return "pencil.tip"
        case .adjust: return "slider.horizontal.3"
        case .replace: return "arrow.triangle.2.circlepath"
        case .background: return "person.crop.rectangle"
        case .global: return "sparkles"
        }
    }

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

    static func decorate(_ image: UIImage, frame: Bool, color: UIColor, text: String,
                         position: CGPoint, amount: CGFloat, ratio: CGFloat, preview: Bool) -> UIImage {
        let edge = max(image.size.width, image.size.height)
        let scale = preview ? min(1, 900 / edge) : 1
        var size = CGSize(width: max(1, round(image.size.width*scale)), height: max(1, round(image.size.height*scale)))
        if frame {
            let side = max(size.width, size.height)
            size = CGSize(width: round(side * min(1, ratio)), height: round(side / max(1, ratio)))
        }
        return PhotoSelection.render(size) { ctx in
            let bounds = CGRect(origin: .zero, size: size)
            if frame {
                ctx.setFillColor(color.cgColor)
                ctx.fill(bounds)
                let fit = min(size.width/image.size.width, size.height/image.size.height) * (1-amount)
                let w = image.size.width*fit, h = image.size.height*fit
                image.draw(in: CGRect(x: (size.width-w)/2, y: (size.height-h)/2, width: w, height: h))
            } else {
                image.draw(in: bounds)
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.boldSystemFont(ofSize: min(size.width,size.height)*amount),
                    .foregroundColor: color
                ]
                let label = NSAttributedString(string: text, attributes: attrs)
                let extent = label.size()
                let shrink = min(1, size.width*0.98/max(1,extent.width))
                let w = extent.width*shrink, h = extent.height*shrink
                ctx.translateBy(x: max(0,min(size.width-w, position.x*size.width-w/2)),
                                y: max(0,min(size.height-h, position.y*size.height-h/2)))
                ctx.scaleBy(x: shrink, y: shrink)
                label.draw(at: .zero)
            }
        }
    }

    static func paint(_ image: UIImage, tool: PhotoTool, line: PhotoStroke,
                      anchor: CGPoint?, color: UIColor, block: Int) async throws -> UIImage {
        guard let start = line.points.first, let cg = image.cgImage else { throw Failure("无法读取图片") }
        let size = image.size
        let bounds = CGRect(origin: .zero, size: size)
        let origin = CGPoint(x: start.x * size.width, y: start.y * size.height)
        let mask: UIImage
        if tool == .text {
            let result = try await TextRecognizer.recognize(from: image, forVerification: true)
            let boxes = result.blocks.map { $0.rect(in: size) }.filter { $0.insetBy(dx: -3, dy: -3).contains(origin) }
            guard let box = boxes.min(by: { $0.width*$0.height < $1.width*$1.height }) else {
                throw Failure("没有点中文字，请放大后重试或用消除笔")
            }
            mask = PhotoSelection.render(size) { ctx in
                ctx.fill(box.insetBy(dx: -2, dy: -2).integral)
            }
        } else {
            mask = PhotoSelection(size: size, strokes: [line], inverse: false).tint
        }
        try Task.checkCancellation()
        if tool == .heal || tool == .text {
            return try repair(cg, mask: mask)
        }
        let layer = PhotoSelection.render(size) { ctx in
            if tool == .clone, let anchor {
                image.draw(at: CGPoint(x: origin.x-anchor.x*size.width, y: origin.y-anchor.y*size.height))
            } else if tool == .mosaic {
                let small = CGSize(width: max(1, cg.width/block), height: max(1, cg.height/block))
                let tiles = PhotoSelection.render(small) { _ in image.draw(in: CGRect(origin: .zero, size: small)) }
                ctx.interpolationQuality = .none
                tiles.draw(in: bounds)
            } else {
                ctx.setFillColor(color.cgColor)
                ctx.fill(bounds)
            }
            mask.draw(in: bounds, blendMode: .destinationIn, alpha: 1)
        }
        return PhotoSelection.render(size) { _ in
            image.draw(in: bounds)
            layer.draw(in: bounds)
        }
    }

    // Interpolate across each masked run. Shorter spans receive more weight at crossings.
    private static func repair(_ image: CGImage, mask: UIImage) throws -> UIImage {
        let w = image.width, h = image.height
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        func bitmap(_ input: CGImage) throws -> CGContext {
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w*4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw Failure("图片过大") }
            ctx.draw(input, in: rect)
            return ctx
        }
        guard let tint = mask.cgImage else { throw Failure("选区不可用") }
        let surface = try bitmap(image), stencil = try bitmap(tint)
        guard let pixels = surface.data?.assumingMemoryBound(to: UInt8.self),
              let alpha = stencil.data?.assumingMemoryBound(to: UInt8.self) else { throw Failure("读取失败") }
        defer { withExtendedLifetime(stencil) {} }
        var spans = [Int32](repeating: 0, count: w*h)
        for vertical in [false, true] {
            let length = vertical ? h : w, stride = vertical ? w : 1
            for row in 0..<(vertical ? w : h) {
                try Task.checkCancellation()
                let base = vertical ? row : row*w
                var x = 0
                while x < length {
                    if alpha[4*(base+x*stride)+3] == 0 { x += 1; continue }
                    let first = x
                    while x < length && alpha[4*(base+x*stride)+3] != 0 { x += 1 }
                    if first == 0 && x == length { continue }
                    let a = 4*(base+(first == 0 ? x : first-1)*stride)
                    let b = x == length ? a : 4*(base+x*stride)
                    let span = x-first+1
                    for j in first..<x {
                        let p = base+j*stride, weight = Int(spans[p])
                        for c in 0..<4 {
                            let sample = (Int(pixels[a+c])*(x-j) + Int(pixels[b+c])*(j-first+1))/span
                            pixels[4*p+c] = UInt8(weight == 0 ? sample : (Int(pixels[4*p+c])*span + sample*weight)/(span+weight))
                        }
                        spans[p] = Int32(span)
                    }
                }
            }
        }
        guard let output = surface.makeImage() else { throw Failure("修复失败") }
        return UIImage(cgImage: output)
    }

    static func maskModels(_ provider: AIProviderKind, configuredModel: String = "") -> [String] {
        let presets: [String]
        switch provider {
        case .doubao:
            presets = ["doubao-seedream-5-0-pro-260628", "doubao-seedream-4-5-251128", "doubao-seedream-4-0-250828"]
        case .openAI:
            presets = ["gpt-image-1.5", "gpt-image-1"]
        case .wanx:
            presets = ["wanx2.1-imageedit", "wan2.7-image", "qwen-image-3.0-pro"]
        case .custom:
            presets = ["gpt-image-1"]
        case .deepSeek:
            presets = []
        }
        let trimmed = configuredModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, provider.supportsImageEditing else { return presets }
        var merged = [trimmed]
        for item in presets where !merged.contains(item) {
            merged.append(item)
        }
        return merged
    }

    static func edit(_ image: UIImage, tool: PhotoTool, selection: PhotoSelection?, detail: String,
                     config: AIProviderConfig, key: String) async throws -> UIImage {
        let prompt = tool.prompt(detail)
        if tool == .global {
            return try await AIServiceClient.editWholeImage(image: image, instruction: prompt, config: config, apiKey: key)
        }
        let supported = maskModels(config.provider, configuredModel: config.imageEditModel)
        guard tool.usesMask, config.provider.supportsImageEditing, !config.imageEditModel.isEmpty,
              supported.contains(config.imageEditModel),
              let selection, selection.valid,
              let crop = image.cgImage?.cropping(to: selection.area),
              let mask = selection.tint.cgImage?.cropping(to: selection.area) else {
            throw Failure("请检查选区和修图模型")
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
        let wireMask: UIImage?
        let requestPrompt: String
        if config.provider == .doubao {
            wireMask = nil
            requestPrompt = "仅修改画面中心待编辑区域，保持四周黑色留白边距、构图比例及非目标区域文字和背景纹理完全一致，输出 1:1 方形画幅。" + prompt
        } else {
            wireMask = PhotoSelection.render(square.size) { ctx in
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
            requestPrompt = "仅修改指定区域，保留构图及选区外文字，保持方形画幅。" + prompt
        }
        try Task.checkCancellation()
        let result = try await AIServiceClient.editImage(image: input, mask: wireMask,
            prompt: requestPrompt, config: config, apiKey: key)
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
