import UIKit
import Vision

enum TextRecognitionError: LocalizedError {
    case invalidImage
    case noTextFound

    var errorDescription: String? {
        switch self {
        case .invalidImage:
            return "无法读取图片数据，请重新选择图片。"
        case .noTextFound:
            return "未在图片中识别到文字。"
        }
    }
}

struct OCRResult {
    let normalizedImage: UIImage
    let blocks: [RecognizedTextBlock]

    var fullText: String {
        blocks.map(\.currentText).joined(separator: "\n")
    }
}

struct TextRecognizer {
    static func recognize(from image: UIImage, forVerification: Bool = false) async throws -> OCRResult {
        let normalized = image.normalizedUpImage()
        guard let cgImage = normalized.cgImage else {
            throw TextRecognitionError.invalidImage
        }

        let ocrParams = AgentPolicyStore.currentOCRParamsSnapshot()

        let result: OCRResult = try await withCheckedThrowingContinuation { continuation in
            let request = VNRecognizeTextRequest { request, error in
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }

                guard let observations = request.results as? [VNRecognizedTextObservation],
                      !observations.isEmpty else {
                    continuation.resume(throwing: TextRecognitionError.noTextFound)
                    return
                }

                let imgWidth = CGFloat(cgImage.width)
                let imgHeight = CGFloat(cgImage.height)

                let blocks: [RecognizedTextBlock] = observations.compactMap { observation in
                    guard let candidate = observation.topCandidates(1).first else { return nil }
                    let trimmed = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return nil }

                    // Estimate tilt angle from Vision quadrilateral corners in pixel space
                    let dx = (observation.topRight.x - observation.topLeft.x) * imgWidth
                    let dy = -(observation.topRight.y - observation.topLeft.y) * imgHeight
                    var angle = atan2(dy, dx)
                    if abs(angle) < 0.02 { angle = 0 } // snap nearly-horizontal text to 0

                    // Capture per-character Vision bounding boxes for partial-diff replacement
                    var charBoxes: [CGRect] = []
                    let str = candidate.string
                    var idx = str.startIndex
                    while !forVerification && idx < str.endIndex {
                        let nextIdx = str.index(after: idx)
                        if let boxObs = try? candidate.boundingBox(for: idx..<nextIdx) {
                            charBoxes.append(boxObs.boundingBox)
                        } else {
                            charBoxes.append(.zero)
                        }
                        idx = nextIdx
                    }

                    let leading = str.prefix(while: \.isWhitespace).count
                    var cleanText = trimmed
                    var finalCharBoxes = Array(charBoxes.dropFirst(leading).prefix(cleanText.count))
                    var adjustedBox = observation.boundingBox

                    // Trim isolated trailing crease/shadow artifact glyph (e.g. packaging seam misread as 1 extra char)
                    if !forVerification, cleanText.count >= 4, finalCharBoxes.count == cleanText.count {
                        let boxes = finalCharBoxes
                        let last = boxes[boxes.count - 1]
                        let prev = boxes[boxes.count - 2]
                        let avgWidth = boxes.dropLast().map(\.width).reduce(0, +) / CGFloat(max(1, boxes.count - 1))
                        let gap = last.minX - prev.maxX
                        let weirdGap = avgWidth > 0 && gap > avgWidth * CGFloat(ocrParams.trailingGapRatio)
                        let weirdShape = last.width > 0 && last.height > 0 && (last.height / last.width > CGFloat(ocrParams.trailingAspectRatio) || last.width < avgWidth * CGFloat(ocrParams.trailingNarrowRatio))
                        if (weirdGap || weirdShape) && candidate.confidence < Float(ocrParams.trailingMaxConfidence) {
                            cleanText = String(cleanText.dropLast())
                            finalCharBoxes = Array(boxes.dropLast())
                            let union = finalCharBoxes.filter { !$0.isEmpty }.reduce(CGRect.null) { $0.union($1) }
                            if !union.isNull && !union.isEmpty { adjustedBox = union }
                        }
                    }

                    let asciiLettersOnly = cleanText.unicodeScalars.allSatisfy { CharacterSet.letters.contains($0) && $0.isASCII }
                    let symbolsOnly = cleanText.unicodeScalars.allSatisfy { CharacterSet.punctuationCharacters.union(.symbols).contains($0) }
                    let isTiltedDecorative = abs(angle) > CGFloat(ocrParams.fragmentTiltRad)
                    let isShortLatinFragment = asciiLettersOnly && cleanText.count <= 3 && (adjustedBox.height < CGFloat(ocrParams.fragmentShortLatinHeight) || candidate.confidence < Float(ocrParams.trailingMaxConfidence))
                    let isLowConfFragment = candidate.confidence < Float(ocrParams.fragmentMinConfidence) || (symbolsOnly && cleanText.count <= 2)
                    let isFragment = isTiltedDecorative || isShortLatinFragment || isLowConfFragment

                    return RecognizedTextBlock(
                        originalText: cleanText,
                        boundingBox: adjustedBox,
                        rotationAngle: angle,
                        charBoxes: finalCharBoxes,
                        confidence: candidate.confidence,
                        isFragmentNoise: isFragment
                    )
                }

                if blocks.isEmpty {
                    continuation.resume(throwing: TextRecognitionError.noTextFound)
                } else {
                    continuation.resume(returning: OCRResult(normalizedImage: normalized, blocks: blocks))
                }
            }

            request.recognitionLevel = .accurate
            request.automaticallyDetectsLanguage = true
            let supported = (try? request.supportedRecognitionLanguages()) ?? []
            let desired = ["zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR", "fr-FR", "de-DE", "es-ES", "ru-RU", "it-IT", "pt-BR", "th-TH", "vi-VN", "ar-SA"]
            let filtered = desired.filter { supported.contains($0) }
            request.recognitionLanguages = filtered.isEmpty ? ["zh-Hans", "zh-Hant", "en-US"] : filtered
            request.usesLanguageCorrection = !forVerification

            DispatchQueue.global(qos: .userInitiated).async {
                let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
                do {
                    try handler.perform([request])
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        // Accurate recognition may return the same word box for every glyph.
        // Keep its transcription and use fast recognition for geometry when the strings agree.
        guard !forVerification, result.blocks.contains(where: { block in
            block.charBoxes.contains(where: \.isEmpty) ||
                zip(block.charBoxes, block.charBoxes.dropFirst()).contains { $0.0 == $0.1 }
        }) else { return result }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let fast = VNRecognizeTextRequest()
                fast.recognitionLevel = .fast
                fast.usesLanguageCorrection = false
                let languages = (try? fast.supportedRecognitionLanguages()) ?? []
                let preferred = ["zh-Hans", "zh-Hant", "en-US"].filter { languages.contains($0) }
                if !preferred.isEmpty { fast.recognitionLanguages = preferred }
                let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
                guard (try? handler.perform([fast])) != nil, let observations = fast.results else {
                    continuation.resume(returning: result)
                    return
                }
                let enriched = result.blocks.map { block -> RecognizedTextBlock in
                    let matches = observations.compactMap { observation -> (VNRecognizedText, CGFloat)? in
                        let box = observation.boundingBox
                        let overlap = box.intersection(block.boundingBox)
                        guard !overlap.isEmpty,
                              overlap.width * overlap.height >= 0.65 * max(box.width * box.height,
                                                                           block.boundingBox.width * block.boundingBox.height),
                              let candidate = observation.topCandidates(1).first,
                              candidate.string.trimmingCharacters(in: .whitespacesAndNewlines) == block.originalText else {
                            return nil
                        }
                        return (candidate, overlap.width * overlap.height)
                    }
                    guard let candidate = matches.max(by: { $0.1 < $1.1 })?.0 else { return block }
                    let string = candidate.string
                    let start = string.index(string.startIndex, offsetBy: string.prefix(while: \.isWhitespace).count)
                    var index = start
                    var boxes = [CGRect]()
                    for (offset, character) in block.originalText.enumerated() {
                        let next = string.index(after: index)
                        let fallback = block.charBoxes.indices.contains(offset) ? block.charBoxes[offset] : .zero
                        boxes.append(character.isWhitespace ? .zero :
                            ((try? candidate.boundingBox(for: index..<next))?.boundingBox ?? fallback))
                        index = next
                    }
                    return RecognizedTextBlock(id: block.id, originalText: block.originalText,
                                               boundingBox: block.boundingBox, rotationAngle: block.rotationAngle,
                                               charBoxes: boxes, confidence: block.confidence,
                                               isFragmentNoise: block.isFragmentNoise)
                }
                continuation.resume(returning: OCRResult(normalizedImage: normalized, blocks: enriched))
            }
        }
    }
}

extension UIImage {
    /// Renders the image into an upright (.up) orientation at native pixel resolution
    /// so Vision bounding boxes and CoreGraphics editing share an identical coordinate space.
    func normalizedUpImage() -> UIImage {
        if imageOrientation == .up, cgImage != nil {
            return self
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { _ in
            draw(in: CGRect(origin: .zero, size: size))
        }
    }
}
