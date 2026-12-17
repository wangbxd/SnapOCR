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

    static func suggestedEraseStroke(_ image: UIImage, line: PhotoStroke) async throws -> PhotoStroke? {
        let size = image.size
        let points = line.points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
        let brush = line.width * min(size.width, size.height)
        guard let first = points.first,
              points.contains(where: { hypot($0.x - first.x, $0.y - first.y) >= max(3, brush * 0.35) }) else { return nil }
        let result = try? await TextRecognizer.recognize(from: image, forVerification: true)
        try Task.checkCancellation()
        let boxes = result?.blocks.map { $0.rect(in: size) } ?? []
        let crossed = boxes.filter { box in
            guard box.width > 0, box.height > 0, box.height <= size.height * 0.25,
                  max(box.width, box.height) >= brush,
                  box.width * box.height < size.width * size.height * 0.18 else { return false }
            let samples = points.filter { box.contains($0) }
            guard let first = samples.first, let last = samples.last else { return false }
            let travel = box.width >= box.height ? abs(last.x - first.x) : abs(last.y - first.y)
            return travel >= min(brush * 0.6, max(box.width, box.height) * 0.3)
        }
        guard crossed.count <= 1,
              let box = crossed.first ?? contrastRegion(image, points: points, brush: brush) else { return nil }
        let margin = min(6, max(2, min(box.height, box.width) * 0.08))
        let rect = box.insetBy(dx: -margin, dy: -margin)
            .intersection(CGRect(origin: .zero, size: size))
        let corners = [
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)
        ]
        return PhotoStroke(points: corners.map { CGPoint(x: $0.x / size.width, y: $0.y / size.height) },
                           width: line.width, erase: false, lasso: true)
    }

    // Use a bounded, connected foreground only when the local border is a consistent background.
    private static func contrastRegion(_ image: UIImage, points: [CGPoint], brush: CGFloat) -> CGRect? {
        guard let cg = image.cgImage else { return nil }
        let size = image.size
        let padding = max(brush * 1.5, min(size.width, size.height) * 0.05)
        guard let first = points.first else { return nil }
        let stroke = points.dropFirst().reduce(CGRect(origin: first, size: .zero)) { bounds, point in
            let x = min(bounds.minX, point.x), y = min(bounds.minY, point.y)
            return CGRect(x: x, y: y, width: max(bounds.maxX, point.x) - x, height: max(bounds.maxY, point.y) - y)
        }
        let region = stroke.insetBy(dx: -padding, dy: -padding).integral
            .intersection(CGRect(origin: .zero, size: size))
        guard region.width * region.height <= size.width * size.height * 0.45,
              let cropped = cg.cropping(to: region) else { return nil }
        let scale = min(1, 256 / max(region.width, region.height))
        let width = Int(region.width * scale), height = Int(region.height * scale)
        guard width > 4, height > 4 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let rasterized = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard rasterized else { return nil }
        let corners = [0, width - 1, (height - 1) * width, width * height - 1]
        let background = (0..<3).map { channel in corners.reduce(0) { $0 + Int(pixels[$1 * 4 + channel]) } / 4 }
        func difference(_ index: Int) -> Int {
            max(abs(Int(pixels[index * 4]) - background[0]),
                abs(Int(pixels[index * 4 + 1]) - background[1]),
                abs(Int(pixels[index * 4 + 2]) - background[2]))
        }
        guard corners.allSatisfy({ difference($0) <= 24 }) else { return nil }
        var seeds = points.map { point in
            let x = min(width - 1, max(0, Int((point.x - region.minX) * CGFloat(width) / region.width)))
            let y = min(height - 1, max(0, Int((point.y - region.minY) * CGFloat(height) / region.height)))
            return y * width + x
        }
        seeds.removeAll { difference($0) < 48 }
        guard let seed = seeds.max(by: { difference($0) < difference($1) }) else { return nil }
        var visited = [Bool](repeating: false, count: width * height)
        visited[seed] = true
        var queue = [seed]
        var head = 0
        var left = width, right = 0, top = height, bottom = 0
        while head < queue.count {
            let index = queue[head]
            head += 1
            let x = index % width, y = index / width
            guard x > 0, y > 0, x < width - 1, y < height - 1 else { return nil }
            left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
            for neighbor in [index - 1, index + 1, index - width, index + width]
                where !visited[neighbor] && difference(neighbor) >= 40 {
                visited[neighbor] = true
                queue.append(neighbor)
            }
        }
        let dx = region.width / CGFloat(width), dy = region.height / CGFloat(height)
        guard queue.count >= 20, queue.count < width * height / 3,
              seeds.filter({ visited[$0] }).count * 2 >= seeds.count,
              max(CGFloat(right - left + 1) * dx, CGFloat(bottom - top + 1) * dy) > brush * 1.25 else { return nil }
        return CGRect(x: region.minX + CGFloat(left) * dx, y: region.minY + CGFloat(top) * dy,
                      width: CGFloat(right - left + 1) * dx, height: CGFloat(bottom - top + 1) * dy)
    }

    static func paint(_ image: UIImage, tool: PhotoTool, line: PhotoStroke,
                      anchor: CGPoint?, color: UIColor, block: Int) async throws -> (image: UIImage, mask: UIImage) {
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
            let localParams = await MainActor.run { AgentPolicyStore.shared.localParams(for: .photoLocal) }
            return (try repair(cg, mask: mask, params: localParams), mask)
        }
        if tool == .clone, let anchor {
            let localParams = await MainActor.run { AgentPolicyStore.shared.localParams(for: .photoLocal) }
            let dx = Int(round(origin.x - anchor.x * size.width))
            let dy = Int(round(origin.y - anchor.y * size.height))
            return (try softClone(cg, mask: mask, offsetX: dx, offsetY: dy, params: localParams), mask)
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
        let result = PhotoSelection.render(size) { _ in
            image.draw(in: bounds)
            layer.draw(in: bounds)
        }
        return (result, mask)
    }

    // ROI Masked PatchMatch texture synthesis with span-interpolation seed, cosine feathering and grain matching.
    static func repair(_ image: CGImage, mask: UIImage, params: LocalRenderParams = .defaultParams(for: .photoLocal)) throws -> UIImage {
        let clampedParams = params.clamped()
        let w = image.width, h = image.height
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        func bitmap(_ input: CGImage) throws -> CGContext {
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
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

        var fullMask = [Bool](repeating: false, count: w * h)
        var minX = w, maxX = -1, minY = h, maxY = -1
        var maskPixelCount = 0
        for y in 0..<h {
            let rowOff = y * w
            for x in 0..<w {
                if alpha[(rowOff + x) * 4 + 3] > 0 {
                    fullMask[rowOff + x] = true
                    maskPixelCount += 1
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        guard maxX >= minX, maxY >= minY else {
            return UIImage(cgImage: image)
        }

        // V0.8.5: Policy-driven routing to on-demand CoreML LaMa-Dilated when installed & eligible
        let ringPad = max(4, min(12, clampedParams.bgSampleMarginPx))
        let rMinX = max(0, minX - ringPad), rMaxX = min(w - 1, maxX + ringPad)
        let rMinY = max(0, minY - ringPad), rMaxY = min(h - 1, maxY + ringPad)
        var lumSum = 0.0, lumSqSum = 0.0, ringCnt = 0.0
        for gy in stride(from: rMinY, through: rMaxY, by: 2) {
            for gx in stride(from: rMinX, through: rMaxX, by: 2) where !fullMask[gy * w + gx] {
                let off = (gy * w + gx) * 4
                let l = 0.299 * Double(pixels[off]) + 0.587 * Double(pixels[off + 1]) + 0.114 * Double(pixels[off + 2])
                lumSum += l; lumSqSum += l * l; ringCnt += 1.0
            }
        }
        let borderStdDev = ringCnt > 1.0 ? sqrt(max(0.0, lumSqSum / ringCnt - pow(lumSum / ringCnt, 2))) : 0.0
        if let neuralResult = try? OfflineNeuralEngine.inpaintROI(
            image: image,
            fullMask: fullMask,
            maskBounds: (minX, minY, maxX, maxY),
            maskPixelCount: maskPixelCount,
            borderStdDev: borderStdDev,
            params: clampedParams
        ) {
            return neuralResult
        }

        let bufCount = w * h * 4
        var buffer = Array(UnsafeMutableBufferPointer(start: pixels, count: bufCount))
        try repairMaskedBuffer(
            pixels: &buffer,
            width: w,
            height: h,
            mask: fullMask,
            maskBounds: (minX, minY, maxX, maxY),
            params: clampedParams
        )
        buffer.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                memcpy(pixels, base, bufCount)
            }
        }
        guard let output = surface.makeImage() else { throw Failure("修复失败") }
        return UIImage(cgImage: output)
    }

    /// V0.8.4: Exposure-Matched Soft Clone with distance-field cosine feathering & perimeter brightness matching.
    static func softClone(
        _ image: CGImage,
        mask: UIImage,
        offsetX: Int,
        offsetY: Int,
        params: LocalRenderParams = .defaultParams(for: .photoLocal)
    ) throws -> UIImage {
        let clampedParams = params.clamped()
        let w = image.width, h = image.height
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        func bitmap(_ input: CGImage) throws -> CGContext {
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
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

        var fullMask = [Bool](repeating: false, count: w * h)
        var minX = w, maxX = -1, minY = h, maxY = -1
        var maskPixelCount = 0
        for y in 0..<h {
            let rowOff = y * w
            for x in 0..<w {
                if alpha[(rowOff + x) * 4 + 3] > 0 {
                    fullMask[rowOff + x] = true
                    maskPixelCount += 1
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        guard maxX >= minX, maxY >= minY else {
            return UIImage(cgImage: image)
        }

        let bufCount = w * h * 4
        let orig = Array(UnsafeMutableBufferPointer(start: pixels, count: bufCount))
        var out = orig

        let bw = maxX - minX + 1
        let bh = maxY - minY + 1
        var distField = [Int](repeating: 0, count: bw * bh)
        let inf = bw + bh + 10
        for ly in 0..<bh {
            let gy = minY + ly
            for lx in 0..<bw {
                let gx = minX + lx
                let idx = ly * bw + lx
                if !fullMask[gy * w + gx] {
                    distField[idx] = 0
                } else {
                    let up = ly > 0 ? distField[(ly - 1) * bw + lx] + 1 : 1
                    let left = lx > 0 ? distField[ly * bw + (lx - 1)] + 1 : 1
                    distField[idx] = min(inf, min(up, left))
                }
            }
        }
        for ly in (0..<bh).reversed() {
            let gy = minY + ly
            for lx in (0..<bw).reversed() {
                let gx = minX + lx
                let idx = ly * bw + lx
                guard fullMask[gy * w + gx] else { continue }
                let down = ly + 1 < bh ? distField[(ly + 1) * bw + lx] + 1 : 1
                let right = lx + 1 < bw ? distField[ly * bw + (lx + 1)] + 1 : 1
                distField[idx] = min(distField[idx], min(down, right))
            }
        }

        // Sample destination perimeter ring vs source anchor perimeter ring for exposure matching
        let ringPad = max(4, min(14, clampedParams.bgSampleMarginPx))
        let rMinX = max(0, minX - ringPad), rMaxX = min(w - 1, maxX + ringPad)
        let rMinY = max(0, minY - ringPad), rMaxY = min(h - 1, maxY + ringPad)
        var dstLumSum = 0.0, srcLumSum = 0.0
        var ringCount = 0.0
        for gy in rMinY...rMaxY {
            for gx in rMinX...rMaxX {
                if fullMask[gy * w + gx] { continue }
                let sx = max(0, min(w - 1, gx - offsetX))
                let sy = max(0, min(h - 1, gy - offsetY))
                let dOff = (gy * w + gx) * 4
                let sOff = (sy * w + sx) * 4
                dstLumSum += 0.299 * Double(orig[dOff]) + 0.587 * Double(orig[dOff + 1]) + 0.114 * Double(orig[dOff + 2])
                srcLumSum += 0.299 * Double(orig[sOff]) + 0.587 * Double(orig[sOff + 1]) + 0.114 * Double(orig[sOff + 2])
                ringCount += 1.0
            }
        }
        let rawGain: Double = ringCount > 4.0
            ? max(0.78, min(1.25, (dstLumSum / ringCount) / max(1.0, srcLumSum / ringCount)))
            : 1.0
        let lightStrength = clampedParams.lightingBlendStrength > 0.01 ? clampedParams.lightingBlendStrength : 0.45
        let gain = 1.0 + (rawGain - 1.0) * lightStrength

        let maskSpan = max(1, min(bw, bh))
        let featherPx = max(2.0, Double(maskSpan) * max(0.06, clampedParams.featherRatio) * 0.55)
        for ly in 0..<bh {
            if ly % 32 == 0 { try Task.checkCancellation() }
            let gy = minY + ly
            for lx in 0..<bw {
                let gx = minX + lx
                guard fullMask[gy * w + gx] else { continue }
                let t = max(0.0, min(1.0, Double(distField[ly * bw + lx]) / featherPx))
                let blendAlpha = 0.5 - 0.5 * cos(t * .pi)
                let sx = max(0, min(w - 1, gx - offsetX))
                let sy = max(0, min(h - 1, gy - offsetY))
                let dOff = (gy * w + gx) * 4
                let sOff = (sy * w + sx) * 4
                for c in 0..<3 {
                    let dstV = Double(orig[dOff + c])
                    let srcV = Double(orig[sOff + c]) * gain
                    let mixed = dstV * (1.0 - blendAlpha) + srcV * blendAlpha
                    out[dOff + c] = UInt8(max(0, min(255, Int(round(mixed)))))
                }
            }
        }

        out.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                memcpy(pixels, base, bufCount)
            }
        }
        guard let output = surface.makeImage() else { throw Failure("克隆失败") }
        return UIImage(cgImage: output)
    }

    /// In-place ROI Masked PatchMatch for rectangular erase regions (used by LocalImageTextEditor on complex textures).
    static func repairRectInBuffer(
        pixels: inout [UInt8],
        width: Int,
        height: Int,
        minX: Int,
        minY: Int,
        maxX: Int,
        maxY: Int,
        params: LocalRenderParams
    ) throws {
        let clampedMinX = max(0, min(width - 1, minX))
        let clampedMaxX = max(clampedMinX, min(width - 1, maxX))
        let clampedMinY = max(0, min(height - 1, minY))
        let clampedMaxY = max(clampedMinY, min(height - 1, maxY))
        var mask = [Bool](repeating: false, count: width * height)
        for y in clampedMinY...clampedMaxY {
            let row = y * width
            for x in clampedMinX...clampedMaxX {
                mask[row + x] = true
            }
        }
        try repairMaskedBuffer(
            pixels: &pixels,
            width: width,
            height: height,
            mask: mask,
            maskBounds: (clampedMinX, clampedMinY, clampedMaxX, clampedMaxY),
            params: params.clamped()
        )
    }

    private static func repairMaskedBuffer(
        pixels: inout [UInt8],
        width: Int,
        height: Int,
        mask: [Bool],
        maskBounds: (minX: Int, minY: Int, maxX: Int, maxY: Int),
        params: LocalRenderParams
    ) throws {
        let pad = max(params.patchSearchRadiusPx, params.patchSizePx * 2)
        let roiMinX = max(0, maskBounds.minX - pad)
        let roiMaxX = min(width - 1, maskBounds.maxX + pad)
        let roiMinY = max(0, maskBounds.minY - pad)
        let roiMaxY = min(height - 1, maskBounds.maxY + pad)
        let roiW = roiMaxX - roiMinX + 1
        let roiH = roiMaxY - roiMinY + 1
        guard roiW > 0, roiH > 0 else { return }

        let maxWorkEdge = 768
        let longest = max(roiW, roiH)
        let scale: Double = longest > maxWorkEdge ? Double(maxWorkEdge) / Double(longest) : 1.0
        let workW = scale < 1.0 ? max(16, Int(round(Double(roiW) * scale))) : roiW
        let workH = scale < 1.0 ? max(16, Int(round(Double(roiH) * scale))) : roiH

        var origWork = [UInt8](repeating: 0, count: workW * workH * 4)
        var workMask = [Bool](repeating: false, count: workW * workH)

        if scale >= 1.0 {
            for wy in 0..<workH {
                let sy = roiMinY + wy
                for wx in 0..<workW {
                    let sx = roiMinX + wx
                    let srcIdx = (sy * width + sx) * 4
                    let dstIdx = (wy * workW + wx) * 4
                    origWork[dstIdx] = pixels[srcIdx]
                    origWork[dstIdx + 1] = pixels[srcIdx + 1]
                    origWork[dstIdx + 2] = pixels[srcIdx + 2]
                    origWork[dstIdx + 3] = pixels[srcIdx + 3]
                    workMask[wy * workW + wx] = mask[sy * width + sx]
                }
            }
        } else {
            let invScaleX = Double(roiW) / Double(workW)
            let invScaleY = Double(roiH) / Double(workH)
            for wy in 0..<workH {
                let fy = Double(wy) * invScaleY
                let sy0 = min(roiH - 1, Int(fy))
                let sy1 = min(roiH - 1, sy0 + 1)
                let dy = fy - Double(sy0)
                let gy0 = roiMinY + sy0
                let gy1 = roiMinY + sy1
                for wx in 0..<workW {
                    let fx = Double(wx) * invScaleX
                    let sx0 = min(roiW - 1, Int(fx))
                    let sx1 = min(roiW - 1, sx0 + 1)
                    let dx = fx - Double(sx0)
                    let gx0 = roiMinX + sx0
                    let gx1 = roiMinX + sx1

                    let i00 = (gy0 * width + gx0) * 4
                    let i10 = (gy0 * width + gx1) * 4
                    let i01 = (gy1 * width + gx0) * 4
                    let i11 = (gy1 * width + gx1) * 4
                    let dst = (wy * workW + wx) * 4
                    let w00 = (1.0 - dx) * (1.0 - dy)
                    let w10 = dx * (1.0 - dy)
                    let w01 = (1.0 - dx) * dy
                    let w11 = dx * dy
                    for c in 0..<4 {
                        let v = Double(pixels[i00 + c]) * w00 + Double(pixels[i10 + c]) * w10 +
                                Double(pixels[i01 + c]) * w01 + Double(pixels[i11 + c]) * w11
                        origWork[dst + c] = UInt8(max(0, min(255, Int(round(v)))))
                    }
                    let maskHit = mask[gy0 * width + gx0] || mask[gy0 * width + gx1] ||
                                  mask[gy1 * width + gx0] || mask[gy1 * width + gx1]
                    workMask[wy * workW + wx] = maskHit
                }
            }
        }

        // 1. Seed initialization via fast horizontal + vertical span interpolation
        var canvas = origWork
        try spanInterpolate(pixels: &canvas, mask: workMask, width: workW, height: workH)

        // 2. Build validSourceMap using 2D prefix sum of workMask
        let patchSize = params.patchSizePx
        let half = patchSize / 2
        var prefix = [Int](repeating: 0, count: (workW + 1) * (workH + 1))
        for y in 0..<workH {
            var rowSum = 0
            let pRow = (y + 1) * (workW + 1)
            let prevRow = y * (workW + 1)
            let mRow = y * workW
            for x in 0..<workW {
                if workMask[mRow + x] { rowSum += 1 }
                prefix[pRow + x + 1] = prefix[prevRow + x + 1] + rowSum
            }
        }

        var validSourceMap = [Bool](repeating: false, count: workW * workH)
        var validSources: [Int] = []
        validSources.reserveCapacity(workW * workH / 2)
        if workW > patchSize && workH > patchSize {
            for y in half..<(workH - half) {
                let y0 = y - half
                let y1 = y + half + 1
                let r0 = y0 * (workW + 1)
                let r1 = y1 * (workW + 1)
                let rowOff = y * workW
                for x in half..<(workW - half) {
                    let x0 = x - half
                    let x1 = x + half + 1
                    let maskedCount = prefix[r1 + x1] - prefix[r0 + x1] - prefix[r1 + x0] + prefix[r0 + x0]
                    if maskedCount == 0 {
                        let idx = rowOff + x
                        validSourceMap[idx] = true
                        validSources.append(idx)
                    }
                }
            }
        }

        // Compute mask bounding box in work coordinates
        var wMinX = workW, wMaxX = -1, wMinY = workH, wMaxY = -1
        for y in 0..<workH {
            let row = y * workW
            for x in 0..<workW where workMask[row + x] {
                if x < wMinX { wMinX = x }
                if x > wMaxX { wMaxX = x }
                if y < wMinY { wMinY = y }
                if y > wMaxY { wMaxY = y }
            }
        }

        // 3. PatchMatch propagation + random search (falls back to span interpolation if no valid source exists)
        if !validSources.isEmpty && wMaxX >= wMinX && wMaxY >= wMinY {
            let patchStep = patchSize >= 9 ? 2 : 1
            let scaledSearchRadius = max(4, Int(round(Double(params.patchSearchRadiusPx) * scale)))

            var nnfX = [Int](repeating: -1, count: workW * workH)
            var nnfY = [Int](repeating: -1, count: workW * workH)
            var nnfCost = [Int](repeating: Int.max, count: workW * workH)

            var rngState: UInt64 = 0x9E3779B97F4A7C15 ^ UInt64(bitPattern: Int64(workW &* 131 &+ workH &* 977))
            func nextRand() -> UInt64 {
                rngState ^= rngState << 13
                rngState ^= rngState >> 7
                rngState ^= rngState << 17
                return rngState
            }

            func patchSSD(tx: Int, ty: Int, sx: Int, sy: Int, bestLimit: Int) -> Int {
                var sum = 0
                var dy = -half
                while dy <= half {
                    let ay = ty + dy
                    let by = sy + dy
                    if ay >= 0 && ay < workH {
                        let aRow = ay * workW
                        let bRow = by * workW
                        var dx = -half
                        while dx <= half {
                            let ax = tx + dx
                            if ax >= 0 && ax < workW {
                                let bx = sx + dx
                                let aOff = (aRow + ax) * 4
                                let bOff = (bRow + bx) * 4
                                let dr = Int(canvas[aOff]) - Int(origWork[bOff])
                                let dg = Int(canvas[aOff + 1]) - Int(origWork[bOff + 1])
                                let db = Int(canvas[aOff + 2]) - Int(origWork[bOff + 2])
                                sum += dr * dr + dg * dg + db * db
                                if sum >= bestLimit { return sum }
                            }
                            dx += patchStep
                        }
                    }
                    dy += patchStep
                }
                return sum
            }

            // Initialize NNF for masked pixels
            let srcCount = UInt64(validSources.count)
            for y in wMinY...wMaxY {
                let row = y * workW
                for x in wMinX...wMaxX {
                    let idx = row + x
                    guard workMask[idx] else { continue }
                    let pick = validSources[Int(nextRand() % srcCount)]
                    let sx = pick % workW
                    let sy = pick / workW
                    nnfX[idx] = sx
                    nnfY[idx] = sy
                    nnfCost[idx] = patchSSD(tx: x, ty: y, sx: sx, sy: sy, bestLimit: Int.max)
                }
            }

            for iter in 0..<params.patchIterations {
                try Task.checkCancellation()
                let reverse = (iter % 2 == 1)
                let ySeq: AnySequence<Int> = reverse ? AnySequence((wMinY...wMaxY).reversed()) : AnySequence(wMinY...wMaxY)
                let xSeq: AnySequence<Int> = reverse ? AnySequence((wMinX...wMaxX).reversed()) : AnySequence(wMinX...wMaxX)
                let stepDir = reverse ? 1 : -1

                var rowCounter = 0
                for y in ySeq {
                    rowCounter += 1
                    if rowCounter % 24 == 0 {
                        try Task.checkCancellation()
                    }
                    let row = y * workW
                    for x in xSeq {
                        let idx = row + x
                        guard workMask[idx] else { continue }
                        var bestX = nnfX[idx]
                        var bestY = nnfY[idx]
                        var bestCost = nnfCost[idx]

                        // Horizontal neighbor propagation
                        let nx = x + stepDir
                        if nx >= wMinX && nx <= wMaxX {
                            let nIdx = row + nx
                            if workMask[nIdx] && nnfX[nIdx] >= 0 {
                                let cx = nnfX[nIdx] - stepDir
                                let cy = nnfY[nIdx]
                                if cx >= half && cx < workW - half && cy >= half && cy < workH - half && validSourceMap[cy * workW + cx] {
                                    let c = patchSSD(tx: x, ty: y, sx: cx, sy: cy, bestLimit: bestCost)
                                    if c < bestCost {
                                        bestCost = c; bestX = cx; bestY = cy
                                    }
                                }
                            }
                        }

                        // Vertical neighbor propagation
                        let ny = y + stepDir
                        if ny >= wMinY && ny <= wMaxY {
                            let nIdx = ny * workW + x
                            if workMask[nIdx] && nnfX[nIdx] >= 0 {
                                let cx = nnfX[nIdx]
                                let cy = nnfY[nIdx] - stepDir
                                if cx >= half && cx < workW - half && cy >= half && cy < workH - half && validSourceMap[cy * workW + cx] {
                                    let c = patchSSD(tx: x, ty: y, sx: cx, sy: cy, bestLimit: bestCost)
                                    if c < bestCost {
                                        bestCost = c; bestX = cx; bestY = cy
                                    }
                                }
                            }
                        }

                        // Local random search
                        var r = scaledSearchRadius
                        while r >= 2 {
                            let span = UInt64(r * 2 + 1)
                            let dx = Int(nextRand() % span) - r
                            let dy = Int(nextRand() % span) - r
                            let cx = max(half, min(workW - 1 - half, bestX + dx))
                            let cy = max(half, min(workH - 1 - half, bestY + dy))
                            if validSourceMap[cy * workW + cx] {
                                let c = patchSSD(tx: x, ty: y, sx: cx, sy: cy, bestLimit: bestCost)
                                if c < bestCost {
                                    bestCost = c; bestX = cx; bestY = cy
                                }
                            }
                            r /= 2
                        }

                        nnfX[idx] = bestX
                        nnfY[idx] = bestY
                        nnfCost[idx] = bestCost
                    }
                }

                // Pixel voting reconstruction for smoother coherence across iterations
                var nextCanvas = canvas
                for y in wMinY...wMaxY {
                    let row = y * workW
                    for x in wMinX...wMaxX {
                        let idx = row + x
                        guard workMask[idx] else { continue }
                        var sumR = 0, sumG = 0, sumB = 0, count = 0
                        for dy in -1...1 {
                            let ny = y + dy
                            if ny < wMinY || ny > wMaxY { continue }
                            let nRow = ny * workW
                            for dx in -1...1 {
                                let nx = x + dx
                                if nx < wMinX || nx > wMaxX { continue }
                                let nIdx = nRow + nx
                                if workMask[nIdx] && nnfX[nIdx] >= 0 {
                                    let sx = nnfX[nIdx] - dx
                                    let sy = nnfY[nIdx] - dy
                                    if sx >= 0 && sx < workW && sy >= 0 && sy < workH {
                                        let sOff = (sy * workW + sx) * 4
                                        sumR += Int(origWork[sOff])
                                        sumG += Int(origWork[sOff + 1])
                                        sumB += Int(origWork[sOff + 2])
                                        count += 1
                                    }
                                }
                            }
                        }
                        if count > 0 {
                            let dOff = idx * 4
                            nextCanvas[dOff] = UInt8(sumR / count)
                            nextCanvas[dOff + 1] = UInt8(sumG / count)
                            nextCanvas[dOff + 2] = UInt8(sumB / count)
                        }
                    }
                }
                canvas = nextCanvas
            }
        }

        // 4. Distance-field cosine edge feathering + subtle grain matching
        var distField = [Int](repeating: 0, count: workW * workH)
        let inf = workW + workH + 10
        for y in 0..<workH {
            let row = y * workW
            for x in 0..<workW {
                let idx = row + x
                if !workMask[idx] {
                    distField[idx] = 0
                } else {
                    let up = y > 0 ? distField[(y - 1) * workW + x] + 1 : 1
                    let left = x > 0 ? distField[row + x - 1] + 1 : 1
                    distField[idx] = min(inf, min(up, left))
                }
            }
        }
        for y in (0..<workH).reversed() {
            let row = y * workW
            for x in (0..<workW).reversed() {
                let idx = row + x
                guard workMask[idx] else { continue }
                let down = y + 1 < workH ? distField[(y + 1) * workW + x] + 1 : 1
                let right = x + 1 < workW ? distField[row + x + 1] + 1 : 1
                distField[idx] = min(distField[idx], min(down, right))
            }
        }

        // Estimate background luminance variance for grain matching
        var noiseSigma = 0.0
        if params.noiseMatchStrength > 0.01 && !validSources.isEmpty {
            let sampleStep = max(1, validSources.count / 120)
            var sum = 0.0, sumSq = 0.0, cnt = 0.0
            var i = 0
            while i < validSources.count {
                let sOff = validSources[i] * 4
                let lum = 0.299 * Double(origWork[sOff]) + 0.587 * Double(origWork[sOff + 1]) + 0.114 * Double(origWork[sOff + 2])
                sum += lum
                sumSq += lum * lum
                cnt += 1
                i += sampleStep
            }
            if cnt > 1 {
                let mean = sum / cnt
                noiseSigma = min(10.0, sqrt(max(0.0, sumSq / cnt - mean * mean)) * 0.25)
            }
        }

        let maskSpan = max(1, min(wMaxX - wMinX + 1, wMaxY - wMinY + 1))
        let featherPx = max(2.0, Double(maskSpan) * params.featherRatio * 0.5)
        for y in 0..<workH {
            let row = y * workW
            for x in 0..<workW {
                let idx = row + x
                guard workMask[idx] else { continue }
                let t = max(0.0, min(1.0, Double(distField[idx]) / featherPx))
                let blendAlpha = 0.5 - 0.5 * cos(t * .pi)
                let off = idx * 4
                var grain = 0.0
                if noiseSigma > 0.3 && params.noiseMatchStrength > 0.01 {
                    var n = UInt64(bitPattern: Int64(x &* 374761393 &+ y &* 668265263))
                    n = (n ^ (n >> 13)) &* 1274126177
                    let v1 = Double((n ^ (n >> 16)) & 0xFFFF) / 65535.0
                    n = (n ^ (n >> 11)) &* 2654435761
                    let v2 = Double((n ^ (n >> 15)) & 0xFFFF) / 65535.0
                    grain = ((v1 + v2) - 1.0) * noiseSigma * params.noiseMatchStrength
                }
                for c in 0..<3 {
                    let origV = Double(origWork[off + c])
                    let synthV = Double(canvas[off + c]) + grain
                    let mixed = origV * (1.0 - blendAlpha) + synthV * blendAlpha
                    canvas[off + c] = UInt8(max(0, min(255, Int(round(mixed)))))
                }
            }
        }

        // 5. Paste back into full-resolution buffer ONLY inside mask (pixels outside mask stay 100% lossless)
        if scale >= 1.0 {
            for wy in 0..<workH {
                let gy = roiMinY + wy
                for wx in 0..<workW {
                    let gx = roiMinX + wx
                    guard mask[gy * width + gx] else { continue }
                    let srcOff = (wy * workW + wx) * 4
                    let dstOff = (gy * width + gx) * 4
                    pixels[dstOff] = canvas[srcOff]
                    pixels[dstOff + 1] = canvas[srcOff + 1]
                    pixels[dstOff + 2] = canvas[srcOff + 2]
                }
            }
        } else {
            let scaleX = Double(workW - 1) / Double(max(1, roiW - 1))
            let scaleY = Double(workH - 1) / Double(max(1, roiH - 1))
            for gy in maskBounds.minY...maskBounds.maxY {
                let fy = Double(gy - roiMinY) * scaleY
                let wy0 = max(0, min(workH - 1, Int(fy)))
                let wy1 = min(workH - 1, wy0 + 1)
                let dy = fy - Double(wy0)
                let mRow = gy * width
                for gx in maskBounds.minX...maskBounds.maxX {
                    guard mask[mRow + gx] else { continue }
                    let fx = Double(gx - roiMinX) * scaleX
                    let wx0 = max(0, min(workW - 1, Int(fx)))
                    let wx1 = min(workW - 1, wx0 + 1)
                    let dx = fx - Double(wx0)
                    let i00 = (wy0 * workW + wx0) * 4
                    let i10 = (wy0 * workW + wx1) * 4
                    let i01 = (wy1 * workW + wx0) * 4
                    let i11 = (wy1 * workW + wx1) * 4
                    let w00 = (1.0 - dx) * (1.0 - dy)
                    let w10 = dx * (1.0 - dy)
                    let w01 = (1.0 - dx) * dy
                    let w11 = dx * dy
                    let dstOff = (mRow + gx) * 4
                    for c in 0..<3 {
                        let v = Double(canvas[i00 + c]) * w00 + Double(canvas[i10 + c]) * w10 +
                                Double(canvas[i01 + c]) * w01 + Double(canvas[i11 + c]) * w11
                        pixels[dstOff + c] = UInt8(max(0, min(255, Int(round(v)))))
                    }
                }
            }
        }
    }

    private static func spanInterpolate(pixels: inout [UInt8], mask: [Bool], width w: Int, height h: Int) throws {
        var spans = [Int32](repeating: 0, count: w * h)
        for vertical in [false, true] {
            let length = vertical ? h : w, stride = vertical ? w : 1
            for row in 0..<(vertical ? w : h) {
                if row % 32 == 0 { try Task.checkCancellation() }
                let base = vertical ? row : row * w
                var x = 0
                while x < length {
                    if !mask[base + x * stride] { x += 1; continue }
                    let first = x
                    while x < length && mask[base + x * stride] { x += 1 }
                    if first == 0 && x == length { continue }
                    let a = 4 * (base + (first == 0 ? x : first - 1) * stride)
                    let b = x == length ? a : 4 * (base + x * stride)
                    let span = x - first + 1
                    for j in first..<x {
                        let p = base + j * stride, weight = Int(spans[p])
                        for c in 0..<4 {
                            let sample = (Int(pixels[a + c]) * (x - j) + Int(pixels[b + c]) * (j - first + 1)) / span
                            pixels[4 * p + c] = UInt8(weight == 0 ? sample : (Int(pixels[4 * p + c]) * span + sample * weight) / (span + weight))
                        }
                        spans[p] = Int32(span)
                    }
                }
            }
        }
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
