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
    static func recognize(from image: UIImage) async throws -> OCRResult {
        let normalized = image.normalizedUpImage()
        guard let cgImage = normalized.cgImage else {
            throw TextRecognitionError.invalidImage
        }

        return try await withCheckedThrowingContinuation { continuation in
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
                    while idx < str.endIndex {
                        let nextIdx = str.index(after: idx)
                        if let boxObs = try? candidate.boundingBox(for: idx..<nextIdx) {
                            charBoxes.append(boxObs.boundingBox)
                        } else {
                            charBoxes.append(observation.boundingBox)
                        }
                        idx = nextIdx
                    }

                    // Keep charBoxes aligned with trimmed string if no leading/trailing whitespace
                    let finalCharBoxes = (str == trimmed) ? charBoxes : []

                    return RecognizedTextBlock(
                        originalText: trimmed,
                        boundingBox: observation.boundingBox,
                        rotationAngle: angle,
                        charBoxes: finalCharBoxes
                    )
                }

                if blocks.isEmpty {
                    continuation.resume(throwing: TextRecognitionError.noTextFound)
                } else {
                    continuation.resume(returning: OCRResult(normalizedImage: normalized, blocks: blocks))
                }
            }

            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
            request.usesLanguageCorrection = true

            DispatchQueue.global(qos: .userInitiated).async {
                let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
                do {
                    try handler.perform([request])
                } catch {
                    continuation.resume(throwing: error)
                }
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
