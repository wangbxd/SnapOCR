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
            return "请先点击「配置 / 切换 AI 服务商」填写 \(providerName) 的 API Key。"
        case .aiUnsupportedProvider(let providerName):
            return "\(providerName) 暂不支持直接图像修图，请点击「配置 / 切换 AI 服务商」切换至豆包（火山引擎）或 ChatGPT，或使用「本地极速修图」。"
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

// MARK: - Local Offline Image Text Editor (Per-pixel Bilinear Synthesis + Grain Matching)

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

        // Extract raw RGBA pixel buffer for per-pixel background synthesis
        let bytesPerPixel = 4
        let bytesPerRow = pixelWidth * bytesPerPixel
        var pixelData = [UInt8](repeating: 0, count: pixelHeight * bytesPerRow)

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let bufferContext = CGContext(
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

        bufferContext.draw(cgImage, in: CGRect(origin: .zero, size: pixelSize))

        // Determine whether we can replace ONLY the changed substring (preserving untouched original pixels!)
        let trimmedNewText = newText.trimmingCharacters(in: .newlines)
        let resolvedEdit = resolveSubEdit(target: target, newText: trimmedNewText, style: style, pixelSize: pixelSize)
        let rawRect = resolvedEdit.targetRect
        let textToDraw = resolvedEdit.textToDraw

        let padX = max(3.0, rawRect.height * 0.12)
        let padY = max(3.0, rawRect.height * 0.15)
        let eraseRect = rawRect
            .insetBy(dx: -padX, dy: -padY)
            .intersection(CGRect(origin: .zero, size: pixelSize))

        let minX = max(0, Int(floor(eraseRect.minX)))
        let maxX = min(pixelWidth - 1, Int(ceil(eraseRect.maxX)))
        let minY = max(0, Int(floor(eraseRect.minY)))
        let maxY = min(pixelHeight - 1, Int(ceil(eraseRect.maxY)))

        guard maxX > minX, maxY > minY else {
            throw ImageTextEditError.renderingFailed
        }

        let patchW = maxX - minX + 1
        let patchH = maxY - minY + 1

        // 1. Sample 1D perimeter strips (averaged over a 3px outer band) to preserve glare & local gradients
        let topBandY = max(0, minY - 3)
        let bottomBandY = min(pixelHeight - 1, maxY + 3)
        let leftBandX = max(0, minX - 3)
        let rightBandX = min(pixelWidth - 1, maxX + 3)

        var topStrip = [RGBColor](repeating: RGBColor(r: 128, g: 128, b: 128), count: patchW)
        var bottomStrip = [RGBColor](repeating: RGBColor(r: 128, g: 128, b: 128), count: patchW)
        var leftStrip = [RGBColor](repeating: RGBColor(r: 128, g: 128, b: 128), count: patchH)
        var rightStrip = [RGBColor](repeating: RGBColor(r: 128, g: 128, b: 128), count: patchH)

        for i in 0..<patchW {
            let x = minX + i
            topStrip[i] = sampleVerticalBand(pixelData: pixelData, width: pixelWidth, height: pixelHeight, bytesPerRow: bytesPerRow, x: x, centerY: topBandY, radius: 2)
            bottomStrip[i] = sampleVerticalBand(pixelData: pixelData, width: pixelWidth, height: pixelHeight, bytesPerRow: bytesPerRow, x: x, centerY: bottomBandY, radius: 2)
        }
        for j in 0..<patchH {
            let y = minY + j
            leftStrip[j] = sampleHorizontalBand(pixelData: pixelData, width: pixelWidth, height: pixelHeight, bytesPerRow: bytesPerRow, centerX: leftBandX, y: y, radius: 2)
            rightStrip[j] = sampleHorizontalBand(pixelData: pixelData, width: pixelWidth, height: pixelHeight, bytesPerRow: bytesPerRow, centerX: rightBandX, y: y, radius: 2)
        }

        // Smooth strips slightly (box blur radius 3) so stray dust/pixels don't create vertical streaks
        topStrip = smoothStrip(topStrip, radius: 3)
        bottomStrip = smoothStrip(bottomStrip, radius: 3)
        leftStrip = smoothStrip(leftStrip, radius: 2)
        rightStrip = smoothStrip(rightStrip, radius: 2)

        // Average background & real camera grain intensity from border strips
        let avgBg = averageColor(of: topStrip + bottomStrip)
        let noiseSigma = estimateNoiseSigma(
            pixelData: pixelData,
            width: pixelWidth,
            height: pixelHeight,
            bytesPerRow: bytesPerRow,
            minX: minX,
            maxX: maxX,
            topY: topBandY,
            bottomY: bottomBandY,
            topStrip: topStrip,
            bottomStrip: bottomStrip
        )

        // 2. Sample original foreground text color BEFORE modifying pixelData
        let detectedTextColor = sampleForegroundColor(
            pixelData: pixelData,
            width: pixelWidth,
            height: pixelHeight,
            bytesPerRow: bytesPerRow,
            rect: rawRect,
            background: avgBg
        )
        let finalTextColor = style.customColor ?? detectedTextColor.uiColor

        // 3. Per-pixel bilinear background synthesis + real grain matching + cosine feathered edges
        let featherX = max(4.0, min(CGFloat(patchW) * 0.18, rawRect.height * 0.25))
        let featherY = max(3.0, min(CGFloat(patchH) * 0.25, rawRect.height * 0.22))

        for j in 0..<patchH {
            let y = minY + j
            let ty = CGFloat(j) / CGFloat(max(1, patchH - 1))
            let distY = min(CGFloat(j), CGFloat(patchH - 1 - j))
            let alphaY = cosineRamp(distY / featherY)

            for i in 0..<patchW {
                let x = minX + i
                let tx = CGFloat(i) / CGFloat(max(1, patchW - 1))
                let distX = min(CGFloat(i), CGFloat(patchW - 1 - i))
                let alphaX = cosineRamp(distX / featherX)

                // Smooth perimeter alpha eliminates hard rectangular seams
                let blendAlpha = alphaX * alphaY

                // Vertical interpolation (preserves horizontal glare & lighting changes)
                let vert = RGBColor.lerp(topStrip[i], bottomStrip[i], t: ty)
                // Horizontal interpolation (matches left/right edges smoothly)
                let horiz = RGBColor.lerp(leftStrip[j], rightStrip[j], t: tx)

                // Weight horizontal influence higher near left/right ends, vertical dominant in middle
                let edgeProximityX = max(0, 1.0 - min(distX, rawRect.height) / max(1.0, rawRect.height))
                let horizWeight = 0.55 * edgeProximityX
                var synth = RGBColor.lerp(vert, horiz, t: horizWeight)

                // Inject matching subtle camera luminance grain so patch never looks flat/plastic
                if noiseSigma > 0.4 {
                    let grain = deterministicNoise(x: x, y: y) * noiseSigma * 0.75
                    synth = RGBColor(
                        r: clampByte(synth.r + grain),
                        g: clampByte(synth.g + grain),
                        b: clampByte(synth.b + grain)
                    )
                }

                let offset = y * bytesPerRow + x * 4
                let origR = CGFloat(pixelData[offset])
                let origG = CGFloat(pixelData[offset + 1])
                let origB = CGFloat(pixelData[offset + 2])

                pixelData[offset] = UInt8(clampByte(origR * (1.0 - blendAlpha) + synth.r * blendAlpha))
                pixelData[offset + 1] = UInt8(clampByte(origG * (1.0 - blendAlpha) + synth.g * blendAlpha))
                pixelData[offset + 2] = UInt8(clampByte(origB * (1.0 - blendAlpha) + synth.b * blendAlpha))
            }
        }

        // Convert healed pixel buffer back into CGImage
        guard let healedCGImage = bufferContext.makeImage() else {
            throw ImageTextEditError.renderingFailed
        }
        let healedBase = UIImage(cgImage: healedCGImage, scale: 1.0, orientation: .up)

        // 4. Render replacement text onto an offscreen transparent layer (with art fonts, gradient, skew, glow, stroke, shadow, rotation & blur)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false

        let finalImage = UIGraphicsImageRenderer(size: pixelSize, format: format).image { ctx in
            healedBase.draw(in: CGRect(origin: .zero, size: pixelSize))

            guard !textToDraw.isEmpty else { return }

            let baseFontSize = max(10.0, rawRect.height * 0.84)
            var fontSize = baseFontSize * style.fontSizeScale
            var font = style.fontFamily.uiFont(ofSize: fontSize, weight: style.fontWeight.uiFontWeight)

            let scaledKern = style.letterSpacing * (fontSize / 24.0)
            let measureAttrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .kern: scaledKern
            ]

            // Fit width smoothly if replacement text is longer than original box
            let maxAllowedWidth = max(rawRect.width * 1.18, eraseRect.width)
            let measuredSize = (textToDraw as NSString).size(withAttributes: measureAttrs)
            if measuredSize.width > maxAllowedWidth, measuredSize.width > 0 {
                let shrinkRatio = maxAllowedWidth / measuredSize.width
                fontSize = max(8.0, fontSize * shrinkRatio)
                font = style.fontFamily.uiFont(ofSize: fontSize, weight: style.fontWeight.uiFontWeight)
            }

            let finalKern = style.letterSpacing * (fontSize / 24.0)
            let paragraphStyle = NSMutableParagraphStyle()
            paragraphStyle.alignment = style.alignment.nsTextAlignment

            var fillAttributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: finalTextColor,
                .paragraphStyle: paragraphStyle,
                .kern: finalKern
            ]

            if style.shadowEnabled {
                let shadow = NSShadow()
                shadow.shadowColor = UIColor.black.withAlphaComponent(0.50)
                shadow.shadowOffset = CGSize(width: max(1, fontSize * 0.04), height: max(1, fontSize * 0.05))
                shadow.shadowBlurRadius = max(2, fontSize * 0.10)
                fillAttributes[.shadow] = shadow
            } else if style.neonGlowEnabled {
                let glow = NSShadow()
                glow.shadowColor = finalTextColor.withAlphaComponent(0.85)
                glow.shadowOffset = .zero
                glow.shadowBlurRadius = max(6, fontSize * 0.28)
                fillAttributes[.shadow] = glow
            }

            let finalSize = (textToDraw as NSString).size(withAttributes: [
                .font: font,
                .kern: finalKern
            ])

            let anchorX: CGFloat
            switch style.alignment {
            case .left:
                anchorX = rawRect.minX + finalSize.width * 0.5 + style.offsetX * rawRect.width
            case .center:
                anchorX = rawRect.midX + style.offsetX * rawRect.width
            case .right:
                anchorX = rawRect.maxX - finalSize.width * 0.5 + style.offsetX * rawRect.width
            }
            let anchorY = rawRect.midY + style.offsetY * rawRect.height

            // Draw text into a local transparent patch for clean art gradient, stroke, glow & subtle optical blur
            let blurMargin: CGFloat = max(20.0, fontSize * 0.45)
            let patchSize = CGSize(
                width: ceil(finalSize.width + blurMargin * 2),
                height: ceil(finalSize.height + blurMargin * 2)
            )
            let textDrawRect = CGRect(
                x: blurMargin,
                y: blurMargin,
                width: finalSize.width + 4,
                height: finalSize.height + 4
            )

            let textPatch = UIGraphicsImageRenderer(size: patchSize, format: format).image { patchCtx in
                let pCg = patchCtx.cgContext

                // Optional outer stroke pass drawn cleanly behind the fill
                if style.strokeEnabled {
                    let strokePercent = max(2.0, style.strokeWidth * 3.5)
                    let strokeAttributes: [NSAttributedString.Key: Any] = [
                        .font: font,
                        .foregroundColor: style.strokeColor,
                        .strokeColor: style.strokeColor,
                        .strokeWidth: strokePercent,
                        .paragraphStyle: paragraphStyle,
                        .kern: finalKern
                    ]
                    (textToDraw as NSString).draw(in: textDrawRect, withAttributes: strokeAttributes)
                }

                if style.gradientEnabled {
                    // Render alpha mask of the text, then clip and paint 2-color artistic linear gradient
                    let maskImage = UIGraphicsImageRenderer(size: patchSize, format: format).image { _ in
                        var maskAttrs = fillAttributes
                        maskAttrs[.foregroundColor] = UIColor.white
                        maskAttrs[.shadow] = nil
                        (textToDraw as NSString).draw(in: textDrawRect, withAttributes: maskAttrs)
                    }
                    if let maskCG = maskImage.cgImage,
                       let gradient = CGGradient(
                        colorsSpace: colorSpace,
                        colors: [finalTextColor.cgColor, style.gradientEndColor.cgColor] as CFArray,
                        locations: [0.0, 1.0]
                       ) {
                        pCg.saveGState()
                        if style.neonGlowEnabled {
                            pCg.setShadow(offset: .zero, blur: max(6, fontSize * 0.28), color: finalTextColor.withAlphaComponent(0.85).cgColor)
                        } else if style.shadowEnabled {
                            pCg.setShadow(offset: CGSize(width: max(1, fontSize * 0.04), height: max(1, fontSize * 0.05)), blur: max(2, fontSize * 0.10), color: UIColor.black.withAlphaComponent(0.50).cgColor)
                        }
                        // Flip CTM for CGContext.clip(to:mask:)
                        pCg.translateBy(x: 0, y: patchSize.height)
                        pCg.scaleBy(x: 1, y: -1)
                        pCg.clip(to: CGRect(origin: .zero, size: patchSize), mask: maskCG)
                        pCg.drawLinearGradient(
                            gradient,
                            start: CGPoint(x: 0, y: patchSize.height - textDrawRect.minY),
                            end: CGPoint(x: 0, y: patchSize.height - textDrawRect.maxY),
                            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                        )
                        pCg.restoreGState()
                    }
                } else {
                    (textToDraw as NSString).draw(in: textDrawRect, withAttributes: fillAttributes)
                }
            }

            let blendedPatch: UIImage
            if style.blendSoftness > 0.05 {
                let blurRadius = style.blendSoftness * max(0.5, min(2.4, rawRect.height * 0.022))
                blendedPatch = applySubtleBlur(to: textPatch, radius: blurRadius) ?? textPatch
            } else {
                blendedPatch = textPatch
            }

            // Apply auto-detected tilt + manual rotation + italic skew around text center
            let totalAngle = target.rotationAngle + (style.rotationDegrees * .pi / 180.0)
            let cgCtx = ctx.cgContext
            cgCtx.saveGState()
            cgCtx.translateBy(x: anchorX, y: anchorY)
            if abs(totalAngle) > 0.002 {
                cgCtx.rotate(by: totalAngle)
            }
            if abs(style.italicSkew) > 0.01 {
                let shear = CGAffineTransform(a: 1, b: 0, c: -style.italicSkew, d: 1, tx: 0, ty: 0)
                cgCtx.concatenate(shear)
            }
            blendedPatch.draw(
                at: CGPoint(x: -patchSize.width * 0.5, y: -patchSize.height * 0.5),
                blendMode: .normal,
                alpha: style.textOpacity
            )
            cgCtx.restoreGState()
        }

        if let outputCG = finalImage.cgImage {
            return UIImage(cgImage: outputCG, scale: uprightImage.scale, orientation: .up)
        }
        return finalImage
    }

    // MARK: - Partial-Diff Substring Resolution

    private func resolveSubEdit(
        target: RecognizedTextBlock,
        newText: String,
        style: TextReplacementStyle,
        pixelSize: CGSize
    ) -> (targetRect: CGRect, textToDraw: String) {
        let fullRect = target.rect(in: pixelSize)
        guard style.onlyReplaceChangedPart,
              target.currentText == target.originalText,
              !newText.isEmpty,
              newText != target.originalText else {
            return (fullRect, newText)
        }

        let oldChars = Array(target.originalText)
        let newChars = Array(newText)
        guard target.charBoxes.count == oldChars.count, oldChars.count >= 2 else {
            return (fullRect, newText)
        }

        var prefixLen = 0
        while prefixLen < oldChars.count && prefixLen < newChars.count && oldChars[prefixLen] == newChars[prefixLen] {
            prefixLen += 1
        }

        var suffixLen = 0
        while suffixLen < (oldChars.count - prefixLen) &&
                suffixLen < (newChars.count - prefixLen) &&
                oldChars[oldChars.count - 1 - suffixLen] == newChars[newChars.count - 1 - suffixLen] {
            suffixLen += 1
        }

        // Only do partial replacement if at least 1 character is preserved and old changed range is non-empty
        let oldChangedEnd = oldChars.count - suffixLen
        let newChangedEnd = newChars.count - suffixLen
        guard (prefixLen > 0 || suffixLen > 0), oldChangedEnd > prefixLen else {
            return (fullRect, newText)
        }

        var unionBox = target.charBoxes[prefixLen]
        for idx in (prefixLen + 1)..<oldChangedEnd {
            unionBox = unionBox.union(target.charBoxes[idx])
        }

        let subRect = RecognizedTextBlock.convertVisionRect(unionBox, in: pixelSize)
        guard subRect.width > 2, subRect.height > 2 else {
            return (fullRect, newText)
        }

        let changedSubstring = String(newChars[prefixLen..<newChangedEnd])
        return (subRect, changedSubstring)
    }

    // MARK: - Optical Blur & Pixel Sampling Helpers

    private func applySubtleBlur(to image: UIImage, radius: CGFloat) -> UIImage? {
        guard let ciInput = CIImage(image: image),
              let filter = CIFilter(name: "CIGaussianBlur") else {
            return nil
        }
        filter.setValue(ciInput, forKey: kCIInputImageKey)
        filter.setValue(radius, forKey: kCIInputRadiusKey)
        guard let ciOutput = filter.outputImage else { return nil }
        let context = CIContext(options: nil)
        guard let cgOut = context.createCGImage(ciOutput, from: ciInput.extent) else { return nil }
        return UIImage(cgImage: cgOut, scale: 1.0, orientation: .up)
    }

    private struct RGBColor {
        let r: CGFloat
        let g: CGFloat
        let b: CGFloat

        var uiColor: UIColor {
            UIColor(red: r / 255.0, green: g / 255.0, blue: b / 255.0, alpha: 1.0)
        }

        var luminance: CGFloat {
            0.299 * r + 0.587 * g + 0.114 * b
        }

        func distanceSquared(to other: RGBColor) -> CGFloat {
            let dr = r - other.r
            let dg = g - other.g
            let db = b - other.b
            return dr * dr + dg * dg + db * db
        }

        static func lerp(_ a: RGBColor, _ b: RGBColor, t: CGFloat) -> RGBColor {
            let clamped = max(0, min(1, t))
            return RGBColor(
                r: a.r + (b.r - a.r) * clamped,
                g: a.g + (b.g - a.g) * clamped,
                b: a.b + (b.b - a.b) * clamped
            )
        }
    }

    private func cosineRamp(_ t: CGFloat) -> CGFloat {
        let clamped = max(0, min(1, t))
        return 0.5 - 0.5 * cos(clamped * .pi)
    }

    private func clampByte(_ value: CGFloat) -> CGFloat {
        max(0, min(255, value))
    }

    /// Deterministic zero-mean pseudo-random noise in [-1.5, 1.5] for natural camera film grain
    private func deterministicNoise(x: Int, y: Int) -> CGFloat {
        var n = UInt64(bitPattern: Int64(x &* 374761393 &+ y &* 668265263))
        n = (n ^ (n >> 13)) &* 1274126177
        let v1 = Double((n ^ (n >> 16)) & 0xFFFF) / 65535.0
        n = (n ^ (n >> 11)) &* 2654435761
        let v2 = Double((n ^ (n >> 15)) & 0xFFFF) / 65535.0
        // Triangular distribution centered at 0
        return CGFloat((v1 + v2) - 1.0) * 1.6
    }

    private func sampleVerticalBand(
        pixelData: [UInt8],
        width: Int,
        height: Int,
        bytesPerRow: Int,
        x: Int,
        centerY: Int,
        radius: Int
    ) -> RGBColor {
        let cx = max(0, min(width - 1, x))
        let yStart = max(0, centerY - radius)
        let yEnd = min(height - 1, centerY + radius)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, count: CGFloat = 0
        for y in yStart...yEnd {
            let off = y * bytesPerRow + cx * 4
            r += CGFloat(pixelData[off])
            g += CGFloat(pixelData[off + 1])
            b += CGFloat(pixelData[off + 2])
            count += 1
        }
        return count > 0 ? RGBColor(r: r / count, g: g / count, b: b / count) : RGBColor(r: 255, g: 255, b: 255)
    }

    private func sampleHorizontalBand(
        pixelData: [UInt8],
        width: Int,
        height: Int,
        bytesPerRow: Int,
        centerX: Int,
        y: Int,
        radius: Int
    ) -> RGBColor {
        let cy = max(0, min(height - 1, y))
        let xStart = max(0, centerX - radius)
        let xEnd = min(width - 1, centerX + radius)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, count: CGFloat = 0
        for x in xStart...xEnd {
            let off = cy * bytesPerRow + x * 4
            r += CGFloat(pixelData[off])
            g += CGFloat(pixelData[off + 1])
            b += CGFloat(pixelData[off + 2])
            count += 1
        }
        return count > 0 ? RGBColor(r: r / count, g: g / count, b: b / count) : RGBColor(r: 255, g: 255, b: 255)
    }

    private func smoothStrip(_ strip: [RGBColor], radius: Int) -> [RGBColor] {
        guard strip.count > 2, radius > 0 else { return strip }
        var out = strip
        for i in 0..<strip.count {
            let lo = max(0, i - radius)
            let hi = min(strip.count - 1, i + radius)
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
            let count = CGFloat(hi - lo + 1)
            for k in lo...hi {
                r += strip[k].r
                g += strip[k].g
                b += strip[k].b
            }
            out[i] = RGBColor(r: r / count, g: g / count, b: b / count)
        }
        return out
    }

    private func averageColor(of colors: [RGBColor]) -> RGBColor {
        guard !colors.isEmpty else { return RGBColor(r: 255, g: 255, b: 255) }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        for c in colors {
            r += c.r
            g += c.g
            b += c.b
        }
        let n = CGFloat(colors.count)
        return RGBColor(r: r / n, g: g / n, b: b / n)
    }

    private func estimateNoiseSigma(
        pixelData: [UInt8],
        width: Int,
        height: Int,
        bytesPerRow: Int,
        minX: Int,
        maxX: Int,
        topY: Int,
        bottomY: Int,
        topStrip: [RGBColor],
        bottomStrip: [RGBColor]
    ) -> CGFloat {
        var sumSq: CGFloat = 0
        var count: CGFloat = 0
        let step = max(1, (maxX - minX) / 40)

        var x = minX
        while x <= maxX {
            let idx = x - minX
            for (y, stripColor) in [(topY, topStrip[idx]), (bottomY, bottomStrip[idx])] {
                let off = y * bytesPerRow + x * 4
                let rawLum = 0.299 * CGFloat(pixelData[off]) + 0.587 * CGFloat(pixelData[off + 1]) + 0.114 * CGFloat(pixelData[off + 2])
                let diff = rawLum - stripColor.luminance
                sumSq += diff * diff
                count += 1
            }
            x += step
        }

        guard count > 0 else { return 0 }
        return min(12.0, sqrt(sumSq / count))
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

        let stepX = max(1, (endX - startX) / 28)
        let stepY = max(1, (endY - startY) / 18)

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
                if distSq > 900 {
                    candidates.append((color, distSq))
                }
                x += stepX
            }
            y += stepY
        }

        guard !candidates.isEmpty else {
            return contrastFallbackColor(for: background)
        }

        candidates.sort { $0.distSq > $1.distSq }
        let topCount = max(1, Int(Double(candidates.count) * 0.25))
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
        return background.luminance > 128 ? RGBColor(r: 22, g: 22, b: 22) : RGBColor(r: 242, g: 242, b: 242)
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
