import CoreGraphics
import CoreImage
import UIKit

enum ImageTextEditError: LocalizedError {
    case invalidImage
    case aiNotConfigured(String)
    case aiUnsupportedProvider(String)
    case renderingFailed

    var errorDescription: String? {
        switch self {
        case .invalidImage:
            return "无法读取图片像素数据。"
        case .aiNotConfigured(let providerName):
            return "请先在右上角「AI 设置」中配置 \(providerName) 的 API Key。"
        case .aiUnsupportedProvider(let providerName):
            return "\(providerName) 暂不支持直接图像修图，请在「AI 设置」切换至豆包（火山引擎）或 ChatGPT，或改用「本地极速修图」。"
        case .renderingFailed:
            return "图片合成失败，请重试。"
        }
    }
}

protocol ImageTextEditorProtocol {
    func replaceText(
        in image: UIImage,
        target: RecognizedTextBlock,
        newText: String,
        style: TextReplacementStyle
    ) async throws -> UIImage
}

// MARK: - Local Offline Image Text Editor

struct LocalImageTextEditor: ImageTextEditorProtocol {
    func replaceText(
        in image: UIImage,
        target: RecognizedTextBlock,
        newText: String,
        style: TextReplacementStyle
    ) async throws -> UIImage {
        let uprightImage = image.normalizedUpImage()
        guard let cgImage = uprightImage.cgImage else {
            throw ImageTextEditError.invalidImage
        }

        let pixelWidth = cgImage.width
        let pixelHeight = cgImage.height
        let pixelSize = CGSize(width: pixelWidth, height: pixelHeight)

        // Extract raw RGBA pixel buffer for accurate color sampling
        let bytesPerPixel = 4
        let bytesPerRow = pixelWidth * bytesPerPixel
        var pixelData = [UInt8](repeating: 0, count: pixelHeight * bytesPerRow)

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let sampleContext = CGContext(
                data: &pixelData,
                width: pixelWidth,
                height: pixelHeight,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
              ) else {
            throw ImageTextEditError.invalidImage
        }

        sampleContext.draw(cgImage, in: CGRect(origin: .zero, size: pixelSize))

        // Target rect in pixel coordinates (origin top-left)
        let rawRect = target.rect(in: pixelSize)
        let padX = max(3.0, rawRect.height * 0.10)
        let padY = max(2.0, rawRect.height * 0.12)
        let eraseRect = rawRect
            .insetBy(dx: -padX, dy: -padY)
            .intersection(CGRect(origin: .zero, size: pixelSize))

        // Sample top and bottom border colors for smooth gradient background fill
        let topBg = sampleHorizontalStrip(
            pixelData: pixelData,
            width: pixelWidth,
            height: pixelHeight,
            bytesPerRow: bytesPerRow,
            minX: Int(eraseRect.minX),
            maxX: Int(eraseRect.maxX),
            y: max(0, Int(eraseRect.minY) - 2)
        )
        let bottomBg = sampleHorizontalStrip(
            pixelData: pixelData,
            width: pixelWidth,
            height: pixelHeight,
            bytesPerRow: bytesPerRow,
            minX: Int(eraseRect.minX),
            maxX: Int(eraseRect.maxX),
            y: min(pixelHeight - 1, Int(eraseRect.maxY) + 2)
        )
        let avgBg = RGBColor(
            r: (topBg.r + bottomBg.r) * 0.5,
            g: (topBg.g + bottomBg.g) * 0.5,
            b: (topBg.b + bottomBg.b) * 0.5
        )

        // Auto-detect foreground text color if user didn't pick a custom color
        let detectedTextColor = sampleForegroundColor(
            pixelData: pixelData,
            width: pixelWidth,
            height: pixelHeight,
            bytesPerRow: bytesPerRow,
            rect: rawRect,
            background: avgBg
        )
        let finalTextColor = style.customColor ?? detectedTextColor.uiColor

        // Render full-resolution edited image
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: pixelSize, format: format)

        let resultImage = renderer.image { ctx in
            let cgCtx = ctx.cgContext

            // 1. Draw original image at full pixel resolution
            uprightImage.draw(in: CGRect(origin: .zero, size: pixelSize))

            // 2. Erase original text with subtle vertical gradient + feathered edge
            let feather = max(0, style.backgroundFeather)
            let cornerRadius = min(eraseRect.height * 0.15, 6.0)

            cgCtx.saveGState()
            if feather > 0 {
                cgCtx.setShadow(
                    offset: .zero,
                    blur: feather,
                    color: avgBg.uiColor.withAlphaComponent(0.85).cgColor
                )
            }
            let patchPath = UIBezierPath(roundedRect: eraseRect, cornerRadius: cornerRadius)
            cgCtx.addPath(patchPath.cgPath)
            cgCtx.clip()

            if let gradient = CGGradient(
                colorsSpace: colorSpace,
                colors: [topBg.uiColor.cgColor, bottomBg.uiColor.cgColor] as CFArray,
                locations: [0.0, 1.0]
            ) {
                cgCtx.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: eraseRect.midX, y: eraseRect.minY),
                    end: CGPoint(x: eraseRect.midX, y: eraseRect.maxY),
                    options: []
                )
            } else {
                cgCtx.setFillColor(avgBg.uiColor.cgColor)
                cgCtx.fill(eraseRect)
            }
            cgCtx.restoreGState()

            // 3. Draw replacement text fitted cleanly inside the target box
            let trimmedNewText = newText.trimmingCharacters(in: .newlines)
            guard !trimmedNewText.isEmpty else { return }

            let baseFontSize = max(10.0, rawRect.height * 0.86)
            var fontSize = baseFontSize * style.fontSizeScale
            var font = UIFont.systemFont(ofSize: fontSize, weight: style.fontWeight.uiFontWeight)

            // Shrink font slightly if replacement text is wider than the erase box
            let maxAllowedWidth = max(rawRect.width * 1.15, eraseRect.width)
            let measuredSize = (trimmedNewText as NSString).size(withAttributes: [.font: font])
            if measuredSize.width > maxAllowedWidth, measuredSize.width > 0 {
                let shrinkRatio = maxAllowedWidth / measuredSize.width
                fontSize = max(8.0, fontSize * shrinkRatio)
                font = UIFont.systemFont(ofSize: fontSize, weight: style.fontWeight.uiFontWeight)
            }

            let finalSize = (trimmedNewText as NSString).size(withAttributes: [.font: font])
            let drawX = rawRect.midX - finalSize.width * 0.5 + style.offsetX * rawRect.width
            let drawY = rawRect.midY - finalSize.height * 0.5 + style.offsetY * rawRect.height

            let paragraphStyle = NSMutableParagraphStyle()
            paragraphStyle.alignment = .center

            let attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: finalTextColor,
                .paragraphStyle: paragraphStyle
            ]

            (trimmedNewText as NSString).draw(
                in: CGRect(x: drawX, y: drawY, width: finalSize.width + 2, height: finalSize.height + 2),
                withAttributes: attributes
            )
        }

        // Preserve original scale metadata
        if let outputCG = resultImage.cgImage {
            return UIImage(cgImage: outputCG, scale: uprightImage.scale, orientation: .up)
        }
        return resultImage
    }

    // MARK: - Pixel Sampling Helpers

    private struct RGBColor {
        let r: CGFloat
        let g: CGFloat
        let b: CGFloat

        var uiColor: UIColor {
            UIColor(red: r / 255.0, green: g / 255.0, blue: b / 255.0, alpha: 1.0)
        }

        func distanceSquared(to other: RGBColor) -> CGFloat {
            let dr = r - other.r
            let dg = g - other.g
            let db = b - other.b
            return dr * dr + dg * dg + db * db
        }
    }

    private func sampleHorizontalStrip(
        pixelData: [UInt8],
        width: Int,
        height: Int,
        bytesPerRow: Int,
        minX: Int,
        maxX: Int,
        y: Int
    ) -> RGBColor {
        let clampedY = max(0, min(height - 1, y))
        let startX = max(0, min(width - 1, minX))
        let endX = max(startX, min(width - 1, maxX))
        let step = max(1, (endX - startX) / 24)

        var totalR: CGFloat = 0
        var totalG: CGFloat = 0
        var totalB: CGFloat = 0
        var count: CGFloat = 0

        var x = startX
        while x <= endX {
            let offset = clampedY * bytesPerRow + x * 4
            totalR += CGFloat(pixelData[offset])
            totalG += CGFloat(pixelData[offset + 1])
            totalB += CGFloat(pixelData[offset + 2])
            count += 1
            x += step
        }

        guard count > 0 else { return RGBColor(r: 255, g: 255, b: 255) }
        return RGBColor(r: totalR / count, g: totalG / count, b: totalB / count)
    }

    private func sampleForegroundColor(
        pixelData: [UInt8],
        width: Int,
        height: Int,
        bytesPerRow: Int,
        rect: CGRect,
        background: RGBColor
    ) -> RGBColor {
        let startX = max(0, Int(rect.minX))
        let endX = min(width - 1, Int(rect.maxX))
        let startY = max(0, Int(rect.minY))
        let endY = min(height - 1, Int(rect.maxY))

        guard endX > startX, endY > startY else {
            return contrastFallbackColor(for: background)
        }

        let stepX = max(1, (endX - startX) / 24)
        let stepY = max(1, (endY - startY) / 16)

        var candidates: [(color: RGBColor, distSq: CGFloat)] = []
        var y = startY
        while y <= endY {
            var x = startX
            while x <= endX {
                let offset = y * bytesPerRow + x * 4
                let color = RGBColor(
                    r: CGFloat(pixelData[offset]),
                    g: CGFloat(pixelData[offset + 1]),
                    b: CGFloat(pixelData[offset + 2])
                )
                let distSq = color.distanceSquared(to: background)
                if distSq > 900 { // noticeable contrast from background
                    candidates.append((color, distSq))
                }
                x += stepX
            }
            y += stepY
        }

        guard !candidates.isEmpty else {
            return contrastFallbackColor(for: background)
        }

        // Average top 30% highest-contrast pixels (strokes of the original text)
        candidates.sort { $0.distSq > $1.distSq }
        let topCount = max(1, Int(Double(candidates.count) * 0.30))
        var sumR: CGFloat = 0
        var sumG: CGFloat = 0
        var sumB: CGFloat = 0
        for i in 0..<topCount {
            sumR += candidates[i].color.r
            sumG += candidates[i].color.g
            sumB += candidates[i].color.b
        }
        let divisor = CGFloat(topCount)
        return RGBColor(r: sumR / divisor, g: sumG / divisor, b: sumB / divisor)
    }

    private func contrastFallbackColor(for background: RGBColor) -> RGBColor {
        let luminance = 0.299 * background.r + 0.587 * background.g + 0.114 * background.b
        return luminance > 128 ? RGBColor(r: 20, g: 20, b: 20) : RGBColor(r: 245, g: 245, b: 245)
    }
}

// MARK: - AI Cloud Image Text Editor (Doubao / ChatGPT)

struct AIImageTextEditor: ImageTextEditorProtocol {
    let store: AIProviderStore

    func replaceText(
        in image: UIImage,
        target: RecognizedTextBlock,
        newText: String,
        style: TextReplacementStyle
    ) async throws -> UIImage {
        let config = store.activeConfig
        guard config.provider.supportsImageEditing else {
            throw ImageTextEditError.aiUnsupportedProvider(config.provider.displayName)
        }

        let apiKey = store.apiKey(for: config.provider)
        guard !apiKey.isEmpty else {
            throw ImageTextEditError.aiNotConfigured(config.provider.displayName)
        }

        let upright = image.normalizedUpImage()
        let maskImage = Self.generateTransparentHoleMask(for: target, in: upright)

        let prompt = "Replace the text \"\(target.currentText)\" inside the masked area with \"\(newText)\". Keep the exact same font style, color, lighting, perspective, and surrounding background seamlessly unchanged."

        return try await AIServiceClient.editImage(
            image: upright,
            mask: maskImage,
            prompt: prompt,
            config: config,
            apiKey: apiKey
        )
    }

    /// Generates an RGBA PNG mask where the target text region is transparent (alpha = 0)
    /// and the rest of the image is opaque white, matching OpenAI /v1/images/edits mask format.
    static func generateTransparentHoleMask(for target: RecognizedTextBlock, in image: UIImage) -> UIImage {
        let size = image.size
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        format.opaque = false

        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { ctx in
            let cgCtx = ctx.cgContext
            cgCtx.setFillColor(UIColor.white.cgColor)
            cgCtx.fill(CGRect(origin: .zero, size: size))

            let rawRect = target.rect(in: size)
            let expanded = rawRect
                .insetBy(dx: -max(4, rawRect.height * 0.15), dy: -max(4, rawRect.height * 0.15))
                .intersection(CGRect(origin: .zero, size: size))

            cgCtx.setBlendMode(.clear)
            cgCtx.fill(expanded)
        }
    }
}
