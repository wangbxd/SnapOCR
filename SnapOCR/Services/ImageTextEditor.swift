import CoreGraphics
import CoreImage
import UIKit

enum ImageTextEditError: LocalizedError {
    case invalidImage
    case aiNotConfigured(String)
    case aiUnsupportedProvider(String)
    case renderingFailed
    case misalignedResult
    case textVerificationFailed(String)
    case needsTextReview(UIImage)
    case needsUserConfirmation(UIImage, String)

    var errorDescription: String? {
        switch self {
        case .invalidImage:
            return "无法读取图片像素数据。"
        case .aiNotConfigured(let providerName):
            return "请先点击「配置 / 切换 AI 服务商」填写 \(providerName) 的 API Key。"
        case .aiUnsupportedProvider(let providerName):
            return "\(providerName) 暂不支持直接图像修图，请切换到支持图像编辑的服务商，或使用「本地极速修图」。"
        case .renderingFailed:
            return "图片合成失败，请重试。"
        case .misalignedResult:
            return "模型返回的画布比例已改变，无法对齐原图。"
        case .textVerificationFailed(let recognized):
            return recognized.isEmpty ? "重绘后仍无法识别目标文字，未应用此次修改。" :
                "重绘后识别为「\(recognized.prefix(80))」，与输入不符，未应用此次修改。"
        case .needsTextReview:
            return "设备 OCR 读不清目标文字，请放大核对后决定是否应用。"
        case .needsUserConfirmation(_, let notice):
            return notice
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
    var scene: EvalSceneTag = .document
    var localParamsOverride: LocalRenderParams? = nil

    func replaceText(
        in image: UIImage,
        target: RecognizedTextBlock,
        newText: String,
        style: TextReplacementStyle
    ) async throws -> UIImage {
        let rawLocalParams: LocalRenderParams
        if let override = localParamsOverride {
            rawLocalParams = override
        } else {
            rawLocalParams = await MainActor.run {
                AgentPolicyStore.shared.localParams(for: scene)
            }
        }
        let localParams = rawLocalParams.clamped()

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

        // 1. Sample 1D perimeter strips (margin driven by LocalRenderParams) to preserve glare & local gradients
        let sampleMargin = localParams.bgSampleMarginPx
        let bandRadius = max(2, min(4, sampleMargin / 2))
        let topBandY = max(0, minY - sampleMargin)
        let bottomBandY = min(pixelHeight - 1, maxY + sampleMargin)
        let leftBandX = max(0, minX - sampleMargin)
        let rightBandX = min(pixelWidth - 1, maxX + sampleMargin)

        var topStrip = [RGBColor](repeating: RGBColor(r: 128, g: 128, b: 128), count: patchW)
        var bottomStrip = [RGBColor](repeating: RGBColor(r: 128, g: 128, b: 128), count: patchW)
        var leftStrip = [RGBColor](repeating: RGBColor(r: 128, g: 128, b: 128), count: patchH)
        var rightStrip = [RGBColor](repeating: RGBColor(r: 128, g: 128, b: 128), count: patchH)

        for i in 0..<patchW {
            let x = minX + i
            topStrip[i] = sampleVerticalBand(pixelData: pixelData, width: pixelWidth, height: pixelHeight, bytesPerRow: bytesPerRow, x: x, centerY: topBandY, radius: bandRadius)
            bottomStrip[i] = sampleVerticalBand(pixelData: pixelData, width: pixelWidth, height: pixelHeight, bytesPerRow: bytesPerRow, x: x, centerY: bottomBandY, radius: bandRadius)
        }
        for j in 0..<patchH {
            let y = minY + j
            leftStrip[j] = sampleHorizontalBand(pixelData: pixelData, width: pixelWidth, height: pixelHeight, bytesPerRow: bytesPerRow, centerX: leftBandX, y: y, radius: bandRadius)
            rightStrip[j] = sampleHorizontalBand(pixelData: pixelData, width: pixelWidth, height: pixelHeight, bytesPerRow: bytesPerRow, centerX: rightBandX, y: y, radius: bandRadius)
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
        var style = style
        var foreground = detectedTextColor
        if style.autoMatchStyle {
            let glyphs = target.charBoxes.map { RecognizedTextBlock.convertVisionRect($0, in: pixelSize) }
                .filter { !$0.isEmpty && $0.intersects(rawRect) }
            let estimate = estimateStyle(pixels: pixelData, width: pixelWidth, height: pixelHeight,
                                         glyphs: glyphs.isEmpty ? [rawRect] : glyphs,
                                         background: avgBg, foreground: foreground, rotation: target.rotationAngle,
                                         localParams: localParams)
            style.fontWeight = estimate.weight ?? style.fontWeight
            style.italicSkew = estimate.skew
            if let ring = estimate.stroke {
                foreground = ring.fill
                style.strokeEnabled = true
                style.strokeColor = ring.color.uiColor
                style.strokeWidth = ring.width
            }
        }
        let finalTextColor = style.customColor ?? foreground.uiColor

        // 3. Background erase: use ROI PatchMatch on complex textured backgrounds, otherwise per-pixel bilinear synthesis
        let borderStdDev = estimateBorderColorStdDev(of: topStrip + bottomStrip + leftStrip + rightStrip, mean: avgBg)
        let usePatchMatchErase = (scene == .curvedPack || scene == .signage || scene == .embossed) && borderStdDev > CGFloat(localParams.texturePatchmatchStddev)
        if usePatchMatchErase {
            try PhotoEditAgent.repairRectInBuffer(
                pixels: &pixelData,
                width: pixelWidth,
                height: pixelHeight,
                minX: minX,
                minY: minY,
                maxX: maxX,
                maxY: maxY,
                params: localParams
            )
        } else {
            let featherRatio = CGFloat(max(0.02, localParams.featherRatio))
            let featherX = max(4.0, min(CGFloat(patchW) * featherRatio, rawRect.height * 0.25))
            let featherY = max(3.0, min(CGFloat(patchH) * min(0.35, featherRatio * 1.25), rawRect.height * 0.22))
            let grainStrength = CGFloat(localParams.noiseMatchStrength)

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
                    if noiseSigma > 0.4 && grainStrength > 0.01 {
                        let grain = deterministicNoise(x: x, y: y) * noiseSigma * grainStrength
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

            let baseFontSize = max(10.0, rawRect.height * 0.84 * CGFloat(localParams.fontScaleBias))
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
            let softnessFactor: CGFloat = max(0.0, style.blendSoftness / 0.35)
            let policyBlur: CGFloat = CGFloat(localParams.softBlurRadius) * softnessFactor
            let legacyBlur: CGFloat = style.blendSoftness > 0.05 ? style.blendSoftness * max(0.5, min(2.4, rawRect.height * 0.022)) : 0
            let blurRadius: CGFloat = style.blendSoftness <= 0.01 ? 0 : max(policyBlur, legacyBlur * 0.65)
            if blurRadius > 0.05 {
                blendedPatch = applySubtleBlur(to: textPatch, radius: blurRadius) ?? textPatch
            } else {
                blendedPatch = textPatch
            }

            // Apply auto-detected tilt + manual rotation + italic skew around text center
            let totalAngle = target.rotationAngle + (style.rotationDegrees * .pi / 180.0)
            let lightingStrength = localParams.lightingBlendStrength
            if lightingStrength > 0.01,
               let litLayer = renderLightingModulatedTextLayer(
                patch: blendedPatch,
                patchSize: patchSize,
                anchorX: anchorX,
                anchorY: anchorY,
                totalAngle: totalAngle,
                italicSkew: style.italicSkew,
                healedPixels: pixelData,
                imageWidth: pixelWidth,
                imageHeight: pixelHeight,
                rawBoxHeight: rawRect.height,
                lightingStrength: lightingStrength,
                colorSpace: colorSpace
               ) {
                litLayer.image.draw(
                    at: litLayer.origin,
                    blendMode: .normal,
                    alpha: style.textOpacity
                )
            } else {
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
        guard oldChars.count == newChars.count, target.charBoxes.count == oldChars.count, oldChars.count >= 2 else {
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

        let edited = target.charBoxes[prefixLen..<oldChangedEnd]
        let retained = target.charBoxes.prefix(prefixLen) + target.charBoxes.suffix(suffixLen)
        guard edited.allSatisfy({ box in !box.isEmpty && !retained.contains(box) }) else { return (fullRect, newText) }
        let unionBox = edited.reduce(CGRect.null) { $0.union($1) }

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

    private func estimateStyle(
        pixels: [UInt8], width: Int, height: Int, glyphs: [CGRect], background: RGBColor,
        foreground: RGBColor, rotation: CGFloat,
        localParams: LocalRenderParams = .defaultParams(for: .document)
    ) -> (weight: ReplacementFontWeight?, skew: CGFloat, stroke: (fill: RGBColor, color: RGBColor, width: CGFloat)?) {
        let directions = [(1, 0), (0, 1), (-1, 0), (0, -1)]
        var rings = [Int: (color: RGBColor, fill: RGBColor, count: Int, width: Int, directions: Set<Int>)]()
        var inkCount = 0, sampleCount = 0
        var slants = [CGFloat]()
        func color(_ x: Int, _ y: Int) -> RGBColor {
            let i = (min(height - 1, max(0, y)) * width + min(width - 1, max(0, x))) * 4
            return RGBColor(r: CGFloat(pixels[i]), g: CGFloat(pixels[i + 1]), b: CGFloat(pixels[i + 2]))
        }
        for glyph in glyphs.prefix(24) {
            let rect = glyph.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
            guard rect.width >= 4, rect.height >= 6 else { continue }
            let step = max(1, Int(max(rect.width, rect.height)) / 70)
            var topX: CGFloat = 0, topY: CGFloat = 0, bottomX: CGFloat = 0, bottomY: CGFloat = 0
            var topCount: CGFloat = 0, bottomCount: CGFloat = 0
            for y in stride(from: Int(rect.minY), to: Int(rect.maxY), by: step) {
                for x in stride(from: Int(rect.minX), to: Int(rect.maxX), by: step) {
                    sampleCount += 1
                    let fill = color(x, y)
                    guard fill.distanceSquared(to: background) > 1500 else { continue }
                    if fill.distanceSquared(to: foreground) < 2304 {
                        inkCount += 1
                        if CGFloat(y) < rect.minY + rect.height * 0.32 {
                            topX += CGFloat(x)
                            topY += CGFloat(y)
                            topCount += 1
                        }
                        if CGFloat(y) > rect.maxY - rect.height * 0.32 {
                            bottomX += CGFloat(x)
                            bottomY += CGFloat(y)
                            bottomCount += 1
                        }
                    }
                    for (direction, vector) in directions.enumerated() {
                        let (dx, dy) = vector
                        guard color(x - dx, y - dy).distanceSquared(to: fill) < 1600 else { continue }
                        let edge = color(x + dx, y + dy)
                        guard edge.distanceSquared(to: fill) > 2304,
                              edge.distanceSquared(to: background) > 2304 else { continue }
                        // Reject simple antialiasing between the fill and the background.
                        let nearBlend = [CGFloat(0.25), 0.5, 0.75].contains { t in
                            let mix = RGBColor(r: fill.r * t + background.r * (1 - t),
                                               g: fill.g * t + background.g * (1 - t),
                                               b: fill.b * t + background.b * (1 - t))
                            return edge.distanceSquared(to: mix) < 1600
                        }
                        guard !nearBlend else { continue }
                        var run = 1
                        while run < 5 && edge.distanceSquared(to: color(x + dx * (run + 1), y + dy * (run + 1))) < 1600 {
                            run += 1
                        }
                        guard run >= 2, color(x + dx * (run + 1), y + dy * (run + 1)).distanceSquared(to: background) < 2500 else { continue }
                        let key = Int(edge.r) / 32 * 64 + Int(edge.g) / 32 * 8 + Int(edge.b) / 32
                        var group = rings[key] ?? (edge, fill, 0, 0, [])
                        group.count += 1
                        group.width += run
                        group.directions.insert(direction)
                        rings[key] = group
                    }
                }
            }
            if topCount >= 4, bottomCount >= 4, rect.width < rect.height * 1.8 {
                let vertical = bottomY / bottomCount - topY / topCount
                if vertical > 0 {
                    slants.append((topX / topCount - bottomX / bottomCount) / vertical - tan(rotation))
                }
            }
        }
        let density = CGFloat(inkCount) / CGFloat(max(1, sampleCount))
        let semiThresh = CGFloat(localParams.inkWeightSemibold)
        let heavyThresh = CGFloat(localParams.inkWeightHeavy)
        let blackThresh = min(0.72, heavyThresh + 0.15)
        let weight: ReplacementFontWeight? = inkCount < 12 ? nil :
            (density > blackThresh ? .black : density > heavyThresh ? .heavy : density > semiThresh ? .semibold : .regular)
        slants.sort()
        let median = slants.isEmpty ? 0 : slants[slants.count / 2]
        let consistent = slants.count >= 2 && slants.filter { abs($0 - median) < 0.09 }.count * 3 >= slants.count * 2
        let skew = consistent && abs(median) >= 0.10 && abs(median) <= 0.42 ? min(0.35, max(-0.35, median)) : 0
        let ring = rings.values.filter { $0.count >= max(8, inkCount / 30) && $0.directions.count >= 3 }
            .max { $0.count < $1.count }
        let height = glyphs.first?.height ?? 24
        let stroke = ring.map { (fill: $0.fill, color: $0.color, width: min(5, max(0.5, CGFloat($0.width) / CGFloat($0.count) * 65 / max(8, height)))) }
        return (weight, skew, stroke)
    }

    private func estimateBorderColorStdDev(of colors: [RGBColor], mean: RGBColor) -> CGFloat {
        guard !colors.isEmpty else { return 0 }
        var sumSq: CGFloat = 0
        for c in colors {
            let dr = c.r - mean.r
            let dg = c.g - mean.g
            let db = c.b - mean.b
            sumSq += (dr * dr + dg * dg + db * db) / 3.0
        }
        return sqrt(sumSq / CGFloat(colors.count))
    }

    /// Low-frequency illumination gradient modulation to eliminate "floating sticker" artifacts on local text edits.
    private func renderLightingModulatedTextLayer(
        patch: UIImage,
        patchSize: CGSize,
        anchorX: CGFloat,
        anchorY: CGFloat,
        totalAngle: CGFloat,
        italicSkew: CGFloat,
        healedPixels: [UInt8],
        imageWidth: Int,
        imageHeight: Int,
        rawBoxHeight: CGFloat,
        lightingStrength: Double,
        colorSpace: CGColorSpace
    ) -> (image: UIImage, origin: CGPoint)? {
        let diag = hypot(patchSize.width, patchSize.height) * 0.6 + 8.0
        let minX = max(0, Int(floor(anchorX - diag)))
        let maxX = min(imageWidth - 1, Int(ceil(anchorX + diag)))
        let minY = max(0, Int(floor(anchorY - diag)))
        let maxY = min(imageHeight - 1, Int(ceil(anchorY + diag)))
        let lw = maxX - minX + 1
        let lh = maxY - minY + 1
        guard lw > 0, lh > 0 else { return nil }

        let rowBytes = lw * 4
        var textPixels = [UInt8](repeating: 0, count: lh * rowBytes)
        guard let textCtx = CGContext(
            data: &textPixels,
            width: lw,
            height: lh,
            bitsPerComponent: 8,
            bytesPerRow: rowBytes,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ), let patchCG = patch.cgImage else {
            return nil
        }

        // CoreGraphics context has bottom-left origin; flip to top-left to match UIKit coordinates
        textCtx.translateBy(x: 0, y: CGFloat(lh))
        textCtx.scaleBy(x: 1, y: -1)
        textCtx.translateBy(x: anchorX - CGFloat(minX), y: anchorY - CGFloat(minY))
        if abs(totalAngle) > 0.002 {
            textCtx.rotate(by: totalAngle)
        }
        if abs(italicSkew) > 0.01 {
            let shear = CGAffineTransform(a: 1, b: 0, c: -italicSkew, d: 1, tx: 0, ty: 0)
            textCtx.concatenate(shear)
        }
        // Flip patchCG back upright inside flipped CTM
        textCtx.translateBy(x: 0, y: patchSize.height * 0.5)
        textCtx.scaleBy(x: 1, y: -1)
        textCtx.draw(patchCG, in: CGRect(x: -patchSize.width * 0.5, y: 0, width: patchSize.width, height: patchSize.height))

        // Extract healed background luminance in [minX...maxX, minY...maxY]
        var lum = [Double](repeating: 0, count: lw * lh)
        for y in 0..<lh {
            let gy = minY + y
            let dstRow = y * lw
            let srcRow = gy * imageWidth
            for x in 0..<lw {
                let off = (srcRow + minX + x) * 4
                lum[dstRow + x] = 0.299 * Double(healedPixels[off]) + 0.587 * Double(healedPixels[off + 1]) + 0.114 * Double(healedPixels[off + 2])
            }
        }

        // Separable box blur (O(lw * lh)) to obtain low-frequency illumination map L(x, y)
        let radius = max(4, min(48, Int(round(rawBoxHeight / 5.0))))
        var horiz = [Double](repeating: 0, count: lw * lh)
        for y in 0..<lh {
            let row = y * lw
            var acc = 0.0
            for k in -radius...radius {
                acc += lum[row + max(0, min(lw - 1, k))]
            }
            let denom = Double(2 * radius + 1)
            horiz[row] = acc / denom
            for x in 1..<lw {
                let addIdx = min(lw - 1, x + radius)
                let remIdx = max(0, x - radius - 1)
                acc += lum[row + addIdx] - lum[row + remIdx]
                horiz[row + x] = acc / denom
            }
        }

        var smoothLum = [Double](repeating: 0, count: lw * lh)
        var lumSum = 0.0
        for x in 0..<lw {
            var acc = 0.0
            for k in -radius...radius {
                acc += horiz[max(0, min(lh - 1, k)) * lw + x]
            }
            let denom = Double(2 * radius + 1)
            let v0 = acc / denom
            smoothLum[x] = v0
            lumSum += v0
            for y in 1..<lh {
                let addRow = min(lh - 1, y + radius)
                let remRow = max(0, y - radius - 1)
                acc += horiz[addRow * lw + x] - horiz[remRow * lw + x]
                let v = acc / denom
                smoothLum[y * lw + x] = v
                lumSum += v
            }
        }

        let meanLum = max(1.0, lumSum / Double(lw * lh))
        let strength = max(0.0, min(1.0, lightingStrength))

        for i in 0..<(lw * lh) {
            let off = i * 4
            let a = textPixels[off + 3]
            if a == 0 { continue }
            let factor = max(0.72, min(1.28, smoothLum[i] / meanLum))
            let blend = 1.0 + (factor - 1.0) * strength
            let maxChannel = Double(a) // premultiplied alpha invariant: R,G,B <= A
            textPixels[off] = UInt8(max(0.0, min(maxChannel, round(Double(textPixels[off]) * blend))))
            textPixels[off + 1] = UInt8(max(0.0, min(maxChannel, round(Double(textPixels[off + 1]) * blend))))
            textPixels[off + 2] = UInt8(max(0.0, min(maxChannel, round(Double(textPixels[off + 2]) * blend))))
        }

        guard let outCG = textCtx.makeImage() else { return nil }
        return (UIImage(cgImage: outCG, scale: 1.0, orientation: .up), CGPoint(x: CGFloat(minX), y: CGFloat(minY)))
    }

    private func contrastFallbackColor(for background: RGBColor) -> RGBColor {
        return background.luminance > 128 ? RGBColor(r: 22, g: 22, b: 22) : RGBColor(r: 242, g: 242, b: 242)
    }
}

// MARK: - AI Cloud Image Text Editor (Doubao / ChatGPT)

struct AIImageTextEditor: ImageTextEditorProtocol {
    let store: AIProviderStore
    var scene: EvalSceneTag? = nil
    var analyzeStyle = false
    var fallbackProvider: AIProviderKind? = nil
    var fallbackConfig: AIProviderConfig? = nil
    var configOverride: AIProviderConfig? = nil
    var styleInstruction = ""
    var onModelUsed: @MainActor (AIProviderConfig) -> Void = { _ in }
    var onProgress: @MainActor (String) -> Void = { _ in }

    func replaceText(
        in image: UIImage,
        target: RecognizedTextBlock,
        newText: String,
        style: TextReplacementStyle
    ) async throws -> UIImage {
        let config = configOverride ?? store.activeConfig
        guard config.provider.supportsImageEditing else {
            throw ImageTextEditError.aiUnsupportedProvider(config.provider.displayName)
        }

        let apiKey = store.apiKey(for: config.provider)
        guard !apiKey.isEmpty else {
            throw ImageTextEditError.aiNotConfigured(config.provider.displayName)
        }

        let upright = image.normalizedUpImage()
        guard target.currentText != newText else { return upright }
        await onProgress("裁剪文字与相邻字形…")
        let resolvedScene = scene ?? EvalSceneTag.inferTextScene(target.currentText)
        let activePolicy = await MainActor.run { AgentPolicyStore.shared.policy(for: resolvedScene) }
        let retrievedMemories = await AgentPolicyStore.shared.retrieveMemories(
            for: resolvedScene,
            userInstruction: "\(target.currentText) -> \(newText) \(styleInstruction)"
        )
        let edit = try AITextEditRegion(image: upright, target: target, newText: newText, policy: activePolicy)
        let reference = edit.reference(from: upright)
        var prompt = AgentPolicyStore.composePromptWithMemories(
            basePrompt: edit.prompt,
            userInstruction: styleInstruction.isEmpty ? newText : styleInstruction,
            memories: retrievedMemories
        )
        if analyzeStyle {
            await onProgress("分析字体、描边与光影…")
            do {
                let diagnosis = try await AIServiceClient.analyzeImageStyle(
                    image: reference, config: config, apiKey: apiKey
                )
                prompt += "\n参考风格：\(diagnosis.prefix(280))"
            } catch {
                try Task.checkCancellation()
                await onProgress("风格分析不可用，使用图中原字作为参考…")
            }
        }
        if !styleInstruction.isEmpty {
            prompt = "风格微调要求：\(styleInstruction.prefix(120))。\n" + prompt
        }
        let backup = fallbackConfig ?? fallbackProvider.flatMap { provider -> AIProviderConfig? in
            guard provider != config.provider, provider.supportsImageEditing,
                  !store.apiKey(for: provider).isEmpty else { return nil }
            return store.config(for: provider)
        }
        let expected = newText.precomposedStringWithCanonicalMapping.filter { !$0.isWhitespace }
        var recognized = ""
        var lastCandidate: (image: UIImage, config: AIProviderConfig, recognized: String, spacingIssue: Bool)?
        let totalAttempts = 2
        for attempt in 0..<totalAttempts {
            try Task.checkCancellation()
            let attemptConfig = attempt == 1 ? (backup ?? config) : config
            let attemptKey = attemptConfig.provider == config.provider ? apiKey : store.apiKey(for: attemptConfig.provider)
            await onModelUsed(attemptConfig)
            var instruction = prompt
            if attempt == 1 {
                instruction = "请逐字核对最终文字必须为「\(newText.prefix(160))」，保持字体、位置和周围图像。\n\(prompt)"
            }
            await onProgress(attempt == 0 ? "正在调用 \(attemptConfig.provider.displayName) 局部重绘…" : "使用 \(attemptConfig.provider.displayName) 重新绘制…")
            let output: UIImage
            do {
                output = try await AIServiceClient.editImage(
                    image: reference,
                    mask: attemptConfig.provider == .doubao ? nil : edit.requestMask(forWanx: attemptConfig.provider == .wanx),
                    prompt: instruction,
                    config: attemptConfig,
                    apiKey: attemptKey
                )
            } catch {
                try Task.checkCancellation()
                if let serviceError = error as? AIServiceError {
                    switch serviceError {
                    case .billing, .imageJobTimeout: throw serviceError
                    default: break
                    }
                }
                if attempt == 0 { continue }
                if let lastCandidate {
                    await onModelUsed(lastCandidate.config)
                    throw ImageTextEditError.needsUserConfirmation(lastCandidate.image, Self.verificationNotice(
                        recognized: lastCandidate.recognized, spacingIssue: lastCandidate.spacingIssue
                    ))
                }
                throw error
            }
            await onProgress("对齐色彩并羽化融合…")
            let composed: UIImage
            do {
                composed = try edit.composite(output, onto: upright)
            } catch {
                try Task.checkCancellation()
                if attempt == 0 { continue }
                if lastCandidate != nil { break }
                throw error
            }
            await onProgress("核对重绘文字…")
            var spacingIssue = false
            do {
                let preview = try edit.verificationImage(from: composed)
                let verification = try await TextRecognizer.recognize(from: preview, forVerification: true)
                recognized = verification.fullText
                spacingIssue = newText.count < target.currentText.count &&
                    Self.hasAbnormalWordGap(verification.blocks, expected: newText)
            } catch {
                try Task.checkCancellation()
                recognized = ""
            }
            try Task.checkCancellation()
            if !spacingIssue, recognized.precomposedStringWithCanonicalMapping.filter({ !$0.isWhitespace }) == expected {
                return composed
            }
            lastCandidate = (composed, attemptConfig, recognized, spacingIssue)
        }
        if let lastCandidate {
            await onModelUsed(lastCandidate.config)
            throw ImageTextEditError.needsUserConfirmation(lastCandidate.image, Self.verificationNotice(
                recognized: lastCandidate.recognized, spacingIssue: lastCandidate.spacingIssue
            ))
        }
        throw ImageTextEditError.textVerificationFailed(recognized)
    }

    private static func verificationNotice(recognized: String, spacingIssue: Bool) -> String {
        if spacingIssue { return "检测到删字位置仍有明显空白，可更换模型重新生成。" }
        if recognized.isEmpty { return "设备 OCR 未读清重绘文字，可更换模型重试或放大核对。" }
        return "OCR 回读为「\(recognized.prefix(60))」，与目标有差异，请核对或更换模型重试。"
    }

    static func minimalCrop(from image: UIImage, block: RecognizedTextBlock) -> UIImage {
        let upright = image.normalizedUpImage()
        guard let cg = upright.cgImage else { return upright }
        let size = CGSize(width: cg.width, height: cg.height)
        let bounds = CGRect(origin: .zero, size: size)
        let line = block.rect(in: size).intersection(bounds)
        guard !line.isEmpty else { return upright }
        let crop = line.insetBy(
            dx: -max(line.width * 0.45, line.height * 1.1),
            dy: -max(line.height * 0.8, 12)
        ).integral.intersection(bounds)
        guard !crop.isEmpty, let cropped = cg.cropping(to: crop) else { return upright }
        return UIImage(cgImage: cropped, scale: upright.scale, orientation: .up)
    }

    static func verifyLocalEdit(_ image: UIImage, target: RecognizedTextBlock, replacement: String) async throws -> Bool {
        let region = try AITextEditRegion(image: image, target: target, newText: replacement)
        let preview = try region.verificationImage(from: image)
        do {
            let verification = try await TextRecognizer.recognize(from: preview, forVerification: true)
            let expected = replacement.precomposedStringWithCanonicalMapping.filter { !$0.isWhitespace }
            let actual = verification.fullText.precomposedStringWithCanonicalMapping.filter { !$0.isWhitespace }
            return actual == expected && (replacement.count >= target.currentText.count ||
                !hasAbnormalWordGap(verification.blocks, expected: replacement))
        } catch TextRecognitionError.noTextFound {
            return false
        }
    }

    static func hasAbnormalWordGap(_ blocks: [RecognizedTextBlock], expected: String) -> Bool {
        guard expected.count > 2, expected.range(of: #"^[\p{Han}，。！？、]+$"#, options: .regularExpression) != nil,
              blocks.allSatisfy({ abs($0.rotationAngle) < 0.15 }) else { return false }
        let boxes = blocks.flatMap(\.charBoxes).filter { !$0.isEmpty }.sorted { $0.minX < $1.minX }
        guard boxes.count >= 3 else { return false }
        let widths = boxes.map(\.width).sorted()
        let median = widths[widths.count / 2]
        return zip(boxes, boxes.dropFirst()).contains { left, right in
            abs(left.midY - right.midY) < max(left.height, right.height) * 0.5 &&
                right.minX - left.maxX > median * 0.85
        }
    }

}

private struct AITextEditRegion {
    private static let side: CGFloat = 1024
    let crop: CGRect
    let verificationRect: CGRect
    let viewport: CGRect
    let targets: [CGRect]
    let protected: [CGRect]
    let featherRatio: CGFloat
    let prompt: String

    init(image: UIImage, target: RecognizedTextBlock, newText: String, policy: SceneAgentPolicy? = nil) throws {
        guard let bitmap = image.cgImage else { throw ImageTextEditError.invalidImage }
        let activePolicy = policy ?? SceneAgentPolicy.defaultPolicy(for: .document)
        let marginRatio = CGFloat(min(0.80, max(0.15, activePolicy.cropMarginRatio)))
        self.featherRatio = CGFloat(min(0.25, max(0.05, activePolicy.featherRatio)))
        let size = CGSize(width: bitmap.width, height: bitmap.height)
        let bounds = CGRect(origin: .zero, size: size)
        let line = target.rect(in: size).intersection(bounds)
        guard !line.isEmpty else { throw ImageTextEditError.renderingFailed }
        verificationRect = line.insetBy(dx: -max(2, line.height * 0.15), dy: -max(2, line.height * 0.12))
            .integral.intersection(bounds)
        let crop = line.insetBy(dx: -max(line.width * marginRatio, line.height),
                                dy: -max(line.height * (marginRatio + 0.2), 8)).integral.intersection(bounds)
        self.crop = crop
        let scale = Self.side / max(crop.width, crop.height)
        let viewport = CGRect(x: (Self.side - crop.width * scale) / 2,
                              y: (Self.side - crop.height * scale) / 2,
                              width: crop.width * scale, height: crop.height * scale)
        self.viewport = viewport

        let before = Array(target.currentText)
        let after = Array(newText)
        let boxes = target.charBoxes.map { RecognizedTextBlock.convertVisionRect($0, in: size) }
        var changed = [CGRect]()
        var locked = [CGRect]()
        var instruction = "把原文「\(target.currentText.prefix(160))」改为「\(newText.prefix(160))」。"
        if target.currentText == target.originalText, boxes.count == before.count {
            if before.count == after.count {
                let indices = before.indices.filter { before[$0] != after[$0] }
                let edits = indices.filter { !boxes[$0].isEmpty }
                if edits.count == indices.count {
                    changed = edits.map { boxes[$0] }
                    locked = before.indices.filter { before[$0] == after[$0] && !changed.contains(boxes[$0]) }.map { boxes[$0] }
                }
            }
        }
        if before.count != after.count {
            instruction += "请重新排布整行文字，保持原行起点、字号与正常字距。删字后后续文字紧接前字，不能留下空位；清除行尾残留。"
        }
        let targets = changed.isEmpty ? [line] : changed
        self.targets = targets
        protected = locked.filter { !$0.isEmpty }
        let regions = targets.prefix(20).map { rect in
            let x = (rect.midX - crop.minX) * scale + viewport.minX
            let y = (rect.midY - crop.minY) * scale + viewport.minY
            return "(\(Int(x)),\(Int(y)))"
        }.joined(separator: "、")
        prompt = """
        \(instruction) 目标中心坐标（以左上为原点、1024×1024）：\(regions)。
        \(activePolicy.promptTemplate)
        """
    }

    func reference(from image: UIImage) -> UIImage {
        let scale = viewport.width / crop.width
        let canvas = CGRect(x: 0, y: 0, width: Self.side, height: Self.side)
        return renderer(canvas.size).image { ctx in
            UIColor.black.setFill()
            ctx.fill(canvas)
            ctx.cgContext.clip(to: viewport)
            image.draw(in: CGRect(x: viewport.minX - crop.minX * scale,
                                  y: viewport.minY - crop.minY * scale,
                                  width: CGFloat(image.cgImage!.width) * scale,
                                  height: CGFloat(image.cgImage!.height) * scale))
        }
    }

    func verificationImage(from image: UIImage) throws -> UIImage {
        guard let line = image.cgImage?.cropping(to: verificationRect) else {
            throw ImageTextEditError.renderingFailed
        }
        // Small glyphs need extra pixels for on-device OCR.
        let scale = max(1, min(3, 48 / CGFloat(line.height)))
        let size = CGSize(width: CGFloat(line.width) * scale, height: CGFloat(line.height) * scale)
        return renderer(size).image { _ in UIImage(cgImage: line).draw(in: CGRect(origin: .zero, size: size)) }
    }

    func requestMask(forWanx: Bool) -> UIImage {
        let scale = viewport.width / crop.width
        let canvas = CGRect(x: 0, y: 0, width: Self.side, height: Self.side)
        return renderer(canvas.size).image { ctx in
            (forWanx ? UIColor.black : .white).setFill()
            ctx.fill(canvas)
            ctx.cgContext.clip(to: viewport)
            ctx.cgContext.setShouldAntialias(false)
            func map(_ rect: CGRect) -> CGRect {
                CGRect(x: viewport.minX + (rect.minX - crop.minX) * scale,
                       y: viewport.minY + (rect.minY - crop.minY) * scale,
                       width: rect.width * scale, height: rect.height * scale)
            }
            UIColor.white.setFill()
            ctx.cgContext.setBlendMode(forWanx ? .normal : .clear)
            for rect in targets { ctx.fill(map(expand(rect))) }
            ctx.cgContext.setBlendMode(.normal)
            (forWanx ? UIColor.black : .white).setFill()
            for rect in protected { ctx.fill(map(rect)) }
        }
    }

    func composite(_ result: UIImage, onto original: UIImage) throws -> UIImage {
        let result = result.normalizedUpImage()
        guard let bitmap = result.cgImage, let base = original.cgImage else {
            throw ImageTextEditError.misalignedResult
        }
        let imageBounds = CGRect(x: 0, y: 0, width: base.width, height: base.height)
        let safeCrop = crop.integral.intersection(imageBounds)
        guard safeCrop.width >= 2, safeCrop.height >= 2 else {
            throw ImageTextEditError.renderingFailed
        }
        let generated: UIImage
        if abs(bitmap.width - bitmap.height) <= 4 {
            let scale = Self.side / max(1, viewport.width)
            generated = renderer(safeCrop.size).image { _ in
                result.draw(in: CGRect(x: -viewport.minX * safeCrop.width / max(1, viewport.width),
                                       y: -viewport.minY * safeCrop.width / max(1, viewport.width),
                                       width: safeCrop.width * scale, height: safeCrop.width * scale))
            }
        } else {
            // Models like qwen-image-3.0-pro may return non-square output matching aspect ratio
            generated = renderer(safeCrop.size).image { _ in
                result.draw(in: CGRect(origin: .zero, size: safeCrop.size))
            }
        }
        guard let sourcePatch = base.cropping(to: safeCrop), let generatedPatch = generated.cgImage else {
            throw ImageTextEditError.renderingFailed
        }
        let w = sourcePatch.width, h = sourcePatch.height
        var alpha = [UInt8](repeating: 0, count: w * h)
        let offset = CGRect(origin: .zero, size: CGSize(width: w, height: h))
        for rect in targets {
            let area = expand(rect).offsetBy(dx: -safeCrop.minX, dy: -safeCrop.minY)
            let pixels = area.integral.intersection(offset)
            guard !pixels.isEmpty else { continue }
            let feather = max(1, rect.height * featherRatio)
            for y in Int(pixels.minY)..<Int(pixels.maxY) {
                for x in Int(pixels.minX)..<Int(pixels.maxX) {
                    let dx = CGFloat(x) + 0.5, dy = CGFloat(y) + 0.5
                    let depth = min(min(dx - area.minX, area.maxX - dx), min(dy - area.minY, area.maxY - dy))
                    let t = min(1, max(0, depth / feather))
                    alpha[y * w + x] = max(alpha[y * w + x], UInt8(255 * t * t * (3 - 2 * t)))
                }
            }
        }
        for rect in protected {
            let pixels = rect.offsetBy(dx: -safeCrop.minX, dy: -safeCrop.minY).integral.intersection(offset)
            guard !pixels.isEmpty else { continue }
            for y in Int(pixels.minY)..<Int(pixels.maxY) {
                for x in Int(pixels.minX)..<Int(pixels.maxX) { alpha[y * w + x] = 0 }
            }
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let originalPixels = try pixels(from: sourcePatch, space: colorSpace)
        let editedPixels = try pixels(from: generatedPatch, space: colorSpace)
        var delta = [0, 0, 0]
        var count = 0
        // Match the color in the feathered transition, where the model should retain background.
        for index in alpha.indices where alpha[index] > 10 && alpha[index] < 60 {
            let i = index * 4
            guard originalPixels[i + 3] == 255, editedPixels[i + 3] == 255 else { continue }
            for channel in 0..<3 {
                delta[channel] += min(18, max(-18, Int(originalPixels[i + channel]) - Int(editedPixels[i + channel])))
            }
            count += 1
        }
        var blended = originalPixels
        for index in alpha.indices where alpha[index] > 0 {
            let i = index * 4
            let a = Int(alpha[index])
            let resultAlpha = Int(editedPixels[i + 3])
            for channel in 0..<4 {
                let correction = channel < 3 ? delta[channel] / max(1, count) : 0
                let limit = channel < 3 ? resultAlpha : 255
                let value = min(limit, max(0, Int(editedPixels[i + channel]) + correction))
                blended[i + channel] = UInt8((value * a + Int(originalPixels[i + channel]) * (255 - a) + 127) / 255)
            }
        }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        guard let provider = CGDataProvider(data: Data(blended) as CFData),
              let patch = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                                  space: colorSpace, bitmapInfo: info, provider: provider, decode: nil,
                                  shouldInterpolate: false, intent: .defaultIntent),
              let context = CGContext(data: nil, width: base.width, height: base.height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace, bitmapInfo: info.rawValue) else {
            throw ImageTextEditError.renderingFailed
        }
        context.setBlendMode(.copy)
        context.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
        context.draw(patch, in: CGRect(x: safeCrop.minX, y: CGFloat(base.height) - safeCrop.maxY, width: safeCrop.width, height: safeCrop.height))
        return UIImage(cgImage: context.makeImage() ?? base, scale: original.scale, orientation: .up)
    }

    private func expand(_ rect: CGRect) -> CGRect {
        rect.insetBy(dx: -max(1, rect.height * 0.11), dy: -max(1, rect.height * 0.11))
    }

    private func renderer(_ size: CGSize) -> UIGraphicsImageRenderer {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format)
    }

    private func pixels(from image: CGImage, space: CGColorSpace) throws -> [UInt8] {
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                                          bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space, bitmapInfo: info) else {
                throw ImageTextEditError.renderingFailed
            }
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return pixels
    }
}
