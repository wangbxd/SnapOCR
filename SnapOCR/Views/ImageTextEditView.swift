import SwiftUI
import UIKit

struct ImageTextEditView: View {
    let image: UIImage
    let blocks: [RecognizedTextBlock]
    let showOverlays: Bool
    let onSelectBlock: (RecognizedTextBlock) -> Void

    var body: some View {
        GeometryReader { geometry in
            let fittedRect = aspectFitRect(for: image.size, in: geometry.size)

            ZStack(alignment: .topLeading) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: geometry.size.width, height: geometry.size.height)

                if showOverlays {
                    ForEach(blocks) { block in
                        let localRect = block.rect(in: fittedRect.size)
                        let isModified = block.currentText != block.originalText

                        Button {
                            onSelectBlock(block)
                        } label: {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(isModified ? Color.green.opacity(0.18) : Color.accentColor.opacity(0.12))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4)
                                        .stroke(
                                            isModified ? Color.green : Color.accentColor,
                                            style: StrokeStyle(lineWidth: 1.5, dash: isModified ? [] : [4, 2])
                                        )
                                )
                        }
                        .buttonStyle(.plain)
                        .frame(
                            width: max(localRect.width + 6, 24),
                            height: max(localRect.height + 6, 20)
                        )
                        .position(
                            x: fittedRect.minX + localRect.midX,
                            y: fittedRect.minY + localRect.midY
                        )
                    }
                }
            }
        }
    }

    private func aspectFitRect(for imageSize: CGSize, in containerSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0,
              containerSize.width > 0, containerSize.height > 0 else {
            return .zero
        }
        let widthRatio = containerSize.width / imageSize.width
        let heightRatio = containerSize.height / imageSize.height
        let scale = min(widthRatio, heightRatio)

        let fittedWidth = imageSize.width * scale
        let fittedHeight = imageSize.height * scale
        let x = (containerSize.width - fittedWidth) * 0.5
        let y = (containerSize.height - fittedHeight) * 0.5
        return CGRect(x: x, y: y, width: fittedWidth, height: fittedHeight)
    }
}
