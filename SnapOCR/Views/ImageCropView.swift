import SwiftUI
import UIKit

struct ImageCropView: View {
    let sourceImage: UIImage
    let onCrop: (UIImage) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var workingImage: UIImage
    /// Normalized crop rect in [0, 1] x [0, 1]
    @State private var cropRect: CGRect = CGRect(x: 0.06, y: 0.06, width: 0.88, height: 0.88)
    @State private var dragStartRect: CGRect?
    @State private var activeHandle: CropHandle?

    private enum CropHandle {
        case topLeft, topRight, bottomLeft, bottomRight, move
    }

    init(sourceImage: UIImage, onCrop: @escaping (UIImage) -> Void) {
        self.sourceImage = sourceImage
        self.onCrop = onCrop
        _workingImage = State(initialValue: sourceImage.normalizedUpImage())
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                VStack(spacing: 14) {
                    GeometryReader { geo in
                        let fitted = aspectFitRect(for: workingImage.size, in: geo.size)
                        let box = CGRect(
                            x: fitted.minX + cropRect.minX * fitted.width,
                            y: fitted.minY + cropRect.minY * fitted.height,
                            width: cropRect.width * fitted.width,
                            height: cropRect.height * fitted.height
                        )

                        ZStack(alignment: .topLeading) {
                            Image(uiImage: workingImage)
                                .resizable()
                                .scaledToFit()
                                .frame(width: geo.size.width, height: geo.size.height)

                            // Dimmed outer mask
                            cropMask(fullSize: geo.size, hole: box)
                                .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
                                .allowsHitTesting(false)

                            // Crop frame + rule-of-thirds grid
                            Rectangle()
                                .stroke(Color.white, lineWidth: 1.5)
                                .frame(width: max(1, box.width), height: max(1, box.height))
                                .position(x: box.midX, y: box.midY)
                                .allowsHitTesting(false)

                            gridLines(in: box)
                                .stroke(Color.white.opacity(0.35), lineWidth: 0.7)
                                .allowsHitTesting(false)

                            // 4 corner visual handles
                            cornerHandles(in: box)
                                .allowsHitTesting(false)

                            // Interactive drag layer
                            Color.clear
                                .contentShape(Rectangle())
                                .gesture(
                                    DragGesture(minimumDistance: 0)
                                        .onChanged { value in
                                            handleDragChanged(value, fitted: fitted, currentBox: box)
                                        }
                                        .onEnded { _ in
                                            dragStartRect = nil
                                            activeHandle = nil
                                        }
                                )
                        }
                    }
                    .padding(.horizontal, 12)

                    Text("拖动四角缩放裁剪框，或拖动框内移动选区")
                        .font(.caption)
                        .foregroundStyle(Color.white.opacity(0.75))

                    // Aspect & Rotate Controls
                    HStack(spacing: 10) {
                        presetButton("自由") {
                            cropRect = CGRect(x: 0.04, y: 0.04, width: 0.92, height: 0.92)
                        }
                        presetButton("1:1") {
                            applyAspectRatio(1.0)
                        }
                        presetButton("4:3") {
                            applyAspectRatio(4.0 / 3.0)
                        }
                        presetButton("16:9") {
                            applyAspectRatio(16.0 / 9.0)
                        }
                        Spacer()
                        Button {
                            workingImage = Self.rotate90Clockwise(workingImage)
                            cropRect = CGRect(x: 0.04, y: 0.04, width: 0.92, height: 0.92)
                        } label: {
                            Label("旋转", systemImage: "rotate.right")
                                .font(.caption)
                                .fontWeight(.semibold)
                                .foregroundStyle(Color.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(Color.white.opacity(0.16), in: Capsule())
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                }
            }
            .navigationTitle("手动裁剪图片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成裁剪") {
                        let cropped = performCrop()
                        onCrop(cropped)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    private func presetButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption)
                .fontWeight(.medium)
                .foregroundStyle(Color.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.14), in: Capsule())
        }
    }

    private func cropMask(fullSize: CGSize, hole: CGRect) -> Path {
        var path = Path()
        path.addRect(CGRect(origin: .zero, size: fullSize))
        path.addRect(hole)
        return path
    }

    private func gridLines(in box: CGRect) -> Path {
        var path = Path()
        for i in 1...2 {
            let x = box.minX + box.width * CGFloat(i) / 3.0
            path.move(to: CGPoint(x: x, y: box.minY))
            path.addLine(to: CGPoint(x: x, y: box.maxY))
            let y = box.minY + box.height * CGFloat(i) / 3.0
            path.move(to: CGPoint(x: box.minX, y: y))
            path.addLine(to: CGPoint(x: box.maxX, y: y))
        }
        return path
    }

    private func cornerHandles(in box: CGRect) -> some View {
        let len: CGFloat = 18
        let thick: CGFloat = 3.5
        return ZStack {
            cornerMark(at: CGPoint(x: box.minX, y: box.minY), dx: len, dy: len, thick: thick)
            cornerMark(at: CGPoint(x: box.maxX, y: box.minY), dx: -len, dy: len, thick: thick)
            cornerMark(at: CGPoint(x: box.minX, y: box.maxY), dx: len, dy: -len, thick: thick)
            cornerMark(at: CGPoint(x: box.maxX, y: box.maxY), dx: -len, dy: -len, thick: thick)
        }
    }

    private func cornerMark(at p: CGPoint, dx: CGFloat, dy: CGFloat, thick: CGFloat) -> some View {
        Path { path in
            path.move(to: CGPoint(x: p.x + dx, y: p.y))
            path.addLine(to: p)
            path.addLine(to: CGPoint(x: p.x, y: p.y + dy))
        }
        .stroke(Color.cyan, style: StrokeStyle(lineWidth: thick, lineCap: .round, lineJoin: .round))
    }

    private func handleDragChanged(_ value: DragGesture.Value, fitted: CGRect, currentBox: CGRect) {
        guard fitted.width > 1, fitted.height > 1 else { return }

        if activeHandle == nil {
            dragStartRect = cropRect
            let start = value.startLocation
            let hitRadius: CGFloat = 34
            let corners: [(CropHandle, CGPoint)] = [
                (.topLeft, CGPoint(x: currentBox.minX, y: currentBox.minY)),
                (.topRight, CGPoint(x: currentBox.maxX, y: currentBox.minY)),
                (.bottomLeft, CGPoint(x: currentBox.minX, y: currentBox.maxY)),
                (.bottomRight, CGPoint(x: currentBox.maxX, y: currentBox.maxY))
            ]
            if let closest = corners.min(by: { hypot($0.1.x - start.x, $0.1.y - start.y) < hypot($1.1.x - start.x, $1.1.y - start.y) }),
               hypot(closest.1.x - start.x, closest.1.y - start.y) <= hitRadius {
                activeHandle = closest.0
            } else if currentBox.insetBy(dx: -10, dy: -10).contains(start) {
                activeHandle = .move
            } else {
                return
            }
        }

        guard let startRect = dragStartRect, let handle = activeHandle else { return }
        let dx = value.translation.width / fitted.width
        let dy = value.translation.height / fitted.height
        let minSize: CGFloat = 0.08

        var minX = startRect.minX
        var minY = startRect.minY
        var maxX = startRect.maxX
        var maxY = startRect.maxY

        switch handle {
        case .topLeft:
            minX = min(max(0, startRect.minX + dx), maxX - minSize)
            minY = min(max(0, startRect.minY + dy), maxY - minSize)
        case .topRight:
            maxX = max(min(1, startRect.maxX + dx), minX + minSize)
            minY = min(max(0, startRect.minY + dy), maxY - minSize)
        case .bottomLeft:
            minX = min(max(0, startRect.minX + dx), maxX - minSize)
            maxY = max(min(1, startRect.maxY + dy), minY + minSize)
        case .bottomRight:
            maxX = max(min(1, startRect.maxX + dx), minX + minSize)
            maxY = max(min(1, startRect.maxY + dy), minY + minSize)
        case .move:
            let w = startRect.width
            let h = startRect.height
            minX = min(max(0, startRect.minX + dx), 1 - w)
            minY = min(max(0, startRect.minY + dy), 1 - h)
            maxX = minX + w
            maxY = minY + h
        }

        cropRect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private func applyAspectRatio(_ ratio: CGFloat) {
        let imgW = workingImage.size.width
        let imgH = workingImage.size.height
        guard imgW > 0, imgH > 0 else { return }
        // ratio = (normW * imgW) / (normH * imgH) => normW / normH = ratio * imgH / imgW
        let normRatio = ratio * imgH / imgW
        var w: CGFloat = 0.86
        var h: CGFloat = w / normRatio
        if h > 0.86 {
            h = 0.86
            w = h * normRatio
        }
        cropRect = CGRect(x: (1 - w) * 0.5, y: (1 - h) * 0.5, width: w, height: h)
    }

    private func performCrop() -> UIImage {
        guard let cgImage = workingImage.cgImage else { return workingImage }
        let pxW = CGFloat(cgImage.width)
        let pxH = CGFloat(cgImage.height)
        let pixelRect = CGRect(
            x: (cropRect.minX * pxW).rounded(),
            y: (cropRect.minY * pxH).rounded(),
            width: max(16, (cropRect.width * pxW).rounded()),
            height: max(16, (cropRect.height * pxH).rounded())
        ).intersection(CGRect(x: 0, y: 0, width: pxW, height: pxH))

        guard !pixelRect.isEmpty, let croppedCG = cgImage.cropping(to: pixelRect) else {
            return workingImage
        }
        return UIImage(cgImage: croppedCG, scale: 1.0, orientation: .up)
    }

    private static func rotate90Clockwise(_ image: UIImage) -> UIImage {
        let newSize = CGSize(width: image.size.height, height: image.size.width)
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        return UIGraphicsImageRenderer(size: newSize, format: format).image { ctx in
            ctx.cgContext.translateBy(x: newSize.width * 0.5, y: newSize.height * 0.5)
            ctx.cgContext.rotate(by: .pi / 2)
            image.draw(in: CGRect(x: -image.size.width * 0.5, y: -image.size.height * 0.5, width: image.size.width, height: image.size.height))
        }
    }

    private func aspectFitRect(for imageSize: CGSize, in containerSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0,
              containerSize.width > 0, containerSize.height > 0 else { return .zero }
        let scale = min(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(x: (containerSize.width - w) * 0.5, y: (containerSize.height - h) * 0.5, width: w, height: h)
    }
}
