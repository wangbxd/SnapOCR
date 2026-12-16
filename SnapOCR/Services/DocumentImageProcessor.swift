import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit
import Vision

/// 文档扫描图像处理：边缘检测、透视矫正、增强滤镜、证件 A4 1:1 拼版、斜向水印与多页 PDF。
/// 全部为无状态静态方法，可在后台线程调用。
enum DocumentImageProcessor {
    /// 入库底图长边上限（≈ A4 300 DPI）。
    static let maxStoredDimension: CGFloat = 2480
    /// 证件拼版输出分辨率。
    static let idSheetDPI: CGFloat = 200
    /// A4 物理尺寸（毫米）与 PDF 点尺寸。
    static let a4MM = CGSize(width: 210, height: 297)
    static let a4Points = CGRect(x: 0, y: 0, width: 595.2, height: 841.8)

    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    // MARK: - Edge Detection

    /// 自动检测文档四角（返回左上角原点的归一化坐标），检测失败返回 `nil`。
    static func detectQuad(in image: UIImage) async -> NormalizedQuad? {
        let upright = image.normalizedUpImage()
        guard let cgImage = upright.cgImage else { return nil }
        let docParams = AgentPolicyStore.currentDocParamsSnapshot()
        return await Task.detached(priority: .userInitiated) { () -> NormalizedQuad? in
            let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
            let segmentation = VNDetectDocumentSegmentationRequest()
            if (try? handler.perform([segmentation])) != nil,
               let observation = segmentation.results?.first,
               observation.confidence >= Float(docParams.edgeMinConfidence),
               let detected = DocumentImageProcessor.quad(from: observation) {
                return detected
            }
            let rectangles = VNDetectRectanglesRequest()
            rectangles.maximumObservations = 1
            rectangles.minimumConfidence = Float(docParams.rectMinConfidence)
            rectangles.minimumSize = 0.2
            rectangles.minimumAspectRatio = 0.3
            rectangles.quadratureTolerance = 30
            if (try? handler.perform([rectangles])) != nil,
               let observation = rectangles.results?.first {
                return DocumentImageProcessor.quad(from: observation)
            }
            return nil
        }.value
    }

    private static func quad(from observation: VNRectangleObservation) -> NormalizedQuad? {
        func flip(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: 1 - p.y) }
        let quad = NormalizedQuad(
            topLeft: flip(observation.topLeft),
            topRight: flip(observation.topRight),
            bottomRight: flip(observation.bottomRight),
            bottomLeft: flip(observation.bottomLeft)
        )
        let width = abs(quad.topRight.x - quad.topLeft.x)
        let height = abs(quad.bottomLeft.y - quad.topLeft.y)
        return (width > 0.1 && height > 0.1) ? quad : nil
    }

    // MARK: - Perspective Correction

    /// 按四角透视拉直为正矩形，并限制长边以控制内存。
    static func perspectiveCorrect(_ image: UIImage, quad: NormalizedQuad) -> UIImage {
        let upright = image.normalizedUpImage()
        guard quad != .full, let cgImage = upright.cgImage else {
            return downscaled(upright, maxDimension: maxStoredDimension)
        }
        let width = CGFloat(cgImage.width)
        let height = CGFloat(cgImage.height)
        // CoreImage 坐标系为左下角原点，集中在此处转换。
        func ciPoint(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * width, y: (1 - p.y) * height) }

        let filter = CIFilter.perspectiveCorrection()
        filter.inputImage = CIImage(cgImage: cgImage)
        filter.topLeft = ciPoint(quad.topLeft)
        filter.topRight = ciPoint(quad.topRight)
        filter.bottomRight = ciPoint(quad.bottomRight)
        filter.bottomLeft = ciPoint(quad.bottomLeft)
        guard let output = filter.outputImage,
              let rendered = ciContext.createCGImage(output, from: output.extent.integral) else {
            return downscaled(upright, maxDimension: maxStoredDimension)
        }
        return downscaled(UIImage(cgImage: rendered), maxDimension: maxStoredDimension)
    }

    // MARK: - Filters & Rotation

    static func applyFilter(_ mode: DocumentFilterMode, to image: UIImage) -> UIImage {
        guard mode != .original, let cgImage = image.cgImage else { return image }
        let docParams = AgentPolicyStore.currentDocParamsSnapshot()
        let input = CIImage(cgImage: cgImage)
        var current = input

        switch mode {
        case .original:
            return image
        case .enhance:
            let exposure = CIFilter.exposureAdjust()
            exposure.inputImage = current
            exposure.ev = Float(docParams.enhanceEv)
            current = exposure.outputImage ?? current

            let shadows = CIFilter.highlightShadowAdjust()
            shadows.inputImage = current
            shadows.shadowAmount = Float(docParams.enhanceShadow)
            shadows.highlightAmount = 1.0
            current = shadows.outputImage ?? current

            let controls = CIFilter.colorControls()
            controls.inputImage = current
            controls.contrast = Float(docParams.enhanceContrast)
            controls.brightness = 0.02
            controls.saturation = 0.9
            current = controls.outputImage ?? current

            let sharpen = CIFilter.sharpenLuminance()
            sharpen.inputImage = current
            sharpen.sharpness = Float(docParams.enhanceSharpness)
            current = sharpen.outputImage ?? current
        case .blackAndWhite:
            let shadows = CIFilter.highlightShadowAdjust()
            shadows.inputImage = current
            shadows.shadowAmount = 1.0
            shadows.highlightAmount = 1.0
            current = shadows.outputImage ?? current

            let controls = CIFilter.colorControls()
            controls.inputImage = current
            controls.saturation = 0
            controls.brightness = Float(docParams.bwBrightness)
            controls.contrast = Float(docParams.bwContrast)
            current = controls.outputImage ?? current

            let sharpen = CIFilter.sharpenLuminance()
            sharpen.inputImage = current
            sharpen.sharpness = Float(docParams.bwSharpness)
            current = sharpen.outputImage ?? current
        case .grayscale:
            let controls = CIFilter.colorControls()
            controls.inputImage = current
            controls.saturation = 0
            controls.brightness = 0.03
            controls.contrast = 1.08
            current = controls.outputImage ?? current
        }

        guard let rendered = ciContext.createCGImage(current.cropped(to: input.extent), from: input.extent) else {
            return image
        }
        return UIImage(cgImage: rendered)
    }

    /// 顺时针旋转 `quarterTurns` 个 90°。
    static func rotated(_ image: UIImage, quarterTurns: Int) -> UIImage {
        let turns = ((quarterTurns % 4) + 4) % 4
        let upright = image.normalizedUpImage()
        guard turns != 0, let cgImage = upright.cgImage else { return upright }
        let width = CGFloat(cgImage.width)
        let height = CGFloat(cgImage.height)
        let newSize = turns % 2 == 0 ? CGSize(width: width, height: height) : CGSize(width: height, height: width)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: newSize, format: format).image { context in
            let cg = context.cgContext
            cg.translateBy(x: newSize.width / 2, y: newSize.height / 2)
            cg.rotate(by: CGFloat(turns) * .pi / 2)
            UIImage(cgImage: cgImage).draw(in: CGRect(x: -width / 2, y: -height / 2, width: width, height: height))
        }
    }

    /// 单页渲染：旋转 + 滤镜（不含水印）。
    static func renderPage(_ base: UIImage, page: ScannedPage) -> UIImage {
        applyFilter(page.filterMode, to: rotated(base, quarterTurns: page.quarterTurns))
    }

    static func downscaled(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let pixelWidth = image.size.width * image.scale
        let pixelHeight = image.size.height * image.scale
        let maxSide = max(pixelWidth, pixelHeight)
        guard maxSide > maxDimension else { return image }
        let ratio = maxDimension / maxSide
        let newSize = CGSize(width: floor(pixelWidth * ratio), height: floor(pixelHeight * ratio))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: newSize, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }

    // MARK: - Watermark

    /// 在当前 UIKit 绘图上下文内平铺斜向水印。
    static func drawWatermark(_ config: WatermarkConfig, in rect: CGRect, context: CGContext) {
        guard config.enabled, rect.width > 0, rect.height > 0 else { return }
        let text = config.renderedText() as NSString
        let fontSize = max(10, rect.width * config.size.widthRatio)
        let rgb = config.color.rgb
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: UIColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: CGFloat(min(max(config.opacity, 0.05), 0.6)))
        ]
        let textSize = text.size(withAttributes: attributes)
        let stepX = textSize.width + fontSize * 2.5
        let stepY = textSize.height + fontSize * 3.2
        let half = hypot(rect.width, rect.height) / 2

        context.saveGState()
        context.clip(to: rect)
        context.translateBy(x: rect.midX, y: rect.midY)
        context.rotate(by: CGFloat(config.angleDegrees) * .pi / 180)
        var row = 0
        var y = -half
        while y < half {
            var x = -half - (row % 2 == 0 ? 0 : stepX / 2)
            while x < half {
                text.draw(at: CGPoint(x: x, y: y), withAttributes: attributes)
                x += stepX
            }
            y += stepY
            row += 1
        }
        context.restoreGState()
    }

    static func applyWatermark(_ config: WatermarkConfig, to image: UIImage) -> UIImage {
        guard config.enabled else { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: image.size, format: format).image { context in
            let rect = CGRect(origin: .zero, size: image.size)
            image.draw(in: rect)
            drawWatermark(config, in: rect, context: context.cgContext)
        }
    }

    // MARK: - ID Card A4 1:1 Layout

    /// 证件在 A4 画布上的放置区域（像素）。
    static func idSheetSlots(for template: IDCardTemplate, count: Int, pixelsPerMM: CGFloat) -> [CGRect] {
        let canvasWidth = a4MM.width * pixelsPerMM
        let canvasHeight = a4MM.height * pixelsPerMM
        guard let size = template.sizeMM else {
            let margin = 15 * pixelsPerMM
            return [CGRect(x: margin, y: margin, width: canvasWidth - margin * 2, height: canvasHeight - margin * 2)]
        }
        let width = size.width * pixelsPerMM
        let height = size.height * pixelsPerMM
        let gap = 20 * pixelsPerMM
        let n = max(count, 1)
        let total = CGFloat(n) * height + CGFloat(n - 1) * gap
        let top = (canvasHeight - total) / 2
        return (0..<n).map { index in
            CGRect(x: (canvasWidth - width) / 2, y: top + CGFloat(index) * (height + gap), width: width, height: height)
        }
    }

    /// 将证件各面按真实毫米尺寸 1:1 拼合到 A4 画布并叠加水印。
    static func composeIDSheet(sides: [UIImage], template: IDCardTemplate, watermark: WatermarkConfig) -> UIImage {
        let pixelsPerMM = idSheetDPI / 25.4
        let canvas = CGSize(width: round(a4MM.width * pixelsPerMM), height: round(a4MM.height * pixelsPerMM))
        let slots = idSheetSlots(for: template, count: sides.count, pixelsPerMM: pixelsPerMM)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: canvas, format: format).image { context in
            let cg = context.cgContext
            UIColor.white.setFill()
            cg.fill(CGRect(origin: .zero, size: canvas))
            for (index, side) in sides.enumerated() where index < slots.count {
                let slot = slots[index]
                if template.sizeMM == nil {
                    side.draw(in: aspectFitRect(for: side.size, in: slot))
                    continue
                }
                var card = side
                // 横版证件被竖拍时自动转正，避免裁切。
                if (slot.width > slot.height) != (side.size.width > side.size.height) {
                    card = rotated(side, quarterTurns: 1)
                }
                let radius = template.cornerRadiusMM * pixelsPerMM
                let path = UIBezierPath(roundedRect: slot, cornerRadius: radius)
                cg.saveGState()
                path.addClip()
                card.draw(in: aspectFillRect(for: card.size, in: slot))
                cg.restoreGState()
                UIColor(white: 0.82, alpha: 1).setStroke()
                path.lineWidth = max(1, pixelsPerMM * 0.15)
                path.stroke()
            }
            drawWatermark(watermark, in: CGRect(origin: .zero, size: canvas), context: cg)
        }
    }

    static func aspectFitRect(for size: CGSize, in rect: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return rect }
        let scale = min(rect.width / size.width, rect.height / size.height)
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(x: rect.midX - fitted.width / 2, y: rect.midY - fitted.height / 2, width: fitted.width, height: fitted.height)
    }

    static func aspectFillRect(for size: CGSize, in rect: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return rect }
        let scale = max(rect.width / size.width, rect.height / size.height)
        let filled = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(x: rect.midX - filled.width / 2, y: rect.midY - filled.height / 2, width: filled.width, height: filled.height)
    }

    // MARK: - Document Output (disk based, memory friendly)

    static func pageURL(_ page: ScannedPage, folder: URL) -> URL {
        folder.appendingPathComponent(page.imageFilename)
    }

    static func loadBase(_ page: ScannedPage, folder: URL) -> UIImage? {
        guard let data = try? Data(contentsOf: pageURL(page, folder: folder)) else { return nil }
        return UIImage(data: data)
    }

    /// 文档输出页数：证件为 1 张 A4 拼版，普通文档逐页输出。
    static func outputPageCount(for document: ScannedDocument) -> Int {
        document.template == nil ? document.pages.count : (document.pages.isEmpty ? 0 : 1)
    }

    /// 渲染输出页（含滤镜、旋转、证件拼版与水印）。
    static func outputImage(for document: ScannedDocument, index: Int, folder: URL) -> UIImage? {
        if let template = document.template {
            let sides = document.pages.compactMap { page -> UIImage? in
                guard let base = loadBase(page, folder: folder) else { return nil }
                return renderPage(base, page: page)
            }
            guard !sides.isEmpty else { return nil }
            return composeIDSheet(sides: sides, template: template, watermark: document.watermark)
        }
        guard document.pages.indices.contains(index),
              let base = loadBase(document.pages[index], folder: folder) else { return nil }
        return applyWatermark(document.watermark, to: renderPage(base, page: document.pages[index]))
    }

    /// 生成标准 A4 多页 PDF。
    static func makePDF(for document: ScannedDocument, folder: URL) -> Data {
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextTitle as String: document.title,
            kCGPDFContextCreator as String: "SnapOCR 拍照识字"
        ]
        let renderer = UIGraphicsPDFRenderer(bounds: a4Points, format: format)
        let isSheet = document.template != nil
        let count = outputPageCount(for: document)
        return renderer.pdfData { context in
            for index in 0..<count {
                autoreleasepool {
                    guard let image = outputImage(for: document, index: index, folder: folder) else { return }
                    context.beginPage()
                    let target = isSheet ? a4Points : a4Points.insetBy(dx: 18, dy: 18)
                    let compressed = image.jpegData(compressionQuality: 0.82).flatMap { UIImage(data: $0) } ?? image
                    compressed.draw(in: aspectFitRect(for: compressed.size, in: target))
                }
            }
        }
    }

    /// 生成列表卡片缩略图（JPEG）。
    static func makeCoverData(for document: ScannedDocument, folder: URL) -> Data? {
        guard let image = outputImage(for: document, index: 0, folder: folder) else { return nil }
        return downscaled(image, maxDimension: 480).jpegData(compressionQuality: 0.8)
    }
}
