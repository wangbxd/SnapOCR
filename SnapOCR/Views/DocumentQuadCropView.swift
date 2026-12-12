import SwiftUI
import UIKit

/// 四角拖拽透视矫正：自动检测文档边缘，允许手动拖动四个角点（带局部放大镜）后拉直为正矩形。
/// 支持批量图片逐张确认。
struct DocumentQuadCropView: View {
    let images: [UIImage]
    var title: String = "调整文档边缘"
    let onComplete: ([UIImage]) -> Void
    let onCancel: () -> Void

    @State private var index = 0
    @State private var quad: NormalizedQuad = .inset
    @State private var detecting = false
    @State private var processing = false
    @State private var results: [UIImage] = []
    @State private var draggingCorner: Int?
    @State private var dragLocation: CGPoint = .zero

    private var current: UIImage? {
        images.indices.contains(index) ? images[index].normalizedUpImage() : nil
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                if images.count > 1 {
                    Text("第 \(index + 1) / \(images.count) 张")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.8))
                }
                GeometryReader { proxy in
                    if let image = current {
                        let frame = DocumentImageProcessor.aspectFitRect(
                            for: image.size,
                            in: CGRect(origin: .zero, size: proxy.size).insetBy(dx: 16, dy: 16)
                        )
                        ZStack(alignment: .topLeading) {
                            Image(uiImage: image)
                                .resizable()
                                .frame(width: frame.width, height: frame.height)
                                .position(x: frame.midX, y: frame.midY)

                            quadOverlay(in: frame)

                            if let corner = draggingCorner {
                                magnifier(image: image, frame: frame, corner: corner)
                            }
                        }
                    }
                }
                .overlay {
                    if detecting || processing {
                        ProgressView(processing ? "正在拉直..." : "正在识别边缘...")
                            .padding(14)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                    }
                }

                HStack(spacing: 12) {
                    Button {
                        Task { await autoDetect() }
                    } label: {
                        Label("自动识别", systemImage: "viewfinder")
                    }
                    Button {
                        quad = .full
                    } label: {
                        Label("全图", systemImage: "arrow.up.left.and.arrow.down.right")
                    }
                    Button {
                        quad = .inset
                    } label: {
                        Label("重置", systemImage: "arrow.counterclockwise")
                    }
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .font(.subheadline)
                .disabled(detecting || processing)

                Button {
                    confirmCurrent()
                } label: {
                    Text(index + 1 < images.count ? "确认并处理下一张" : "完成矫正")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                .disabled(detecting || processing || current == nil)
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { onCancel() }
                }
            }
            .task(id: index) { await autoDetect() }
        }
    }

    // MARK: - Overlay

    private func viewPoint(_ normalized: CGPoint, in frame: CGRect) -> CGPoint {
        CGPoint(x: frame.minX + normalized.x * frame.width, y: frame.minY + normalized.y * frame.height)
    }

    @ViewBuilder
    private func quadOverlay(in frame: CGRect) -> some View {
        let points = quad.points.map { viewPoint($0, in: frame) }
        Path { path in
            path.addLines(points)
            path.closeSubpath()
        }
        .fill(Color.orange.opacity(0.16))

        Path { path in
            path.addLines(points)
            path.closeSubpath()
        }
        .stroke(Color.orange, style: StrokeStyle(lineWidth: 2, lineJoin: .round))

        ForEach(0..<4, id: \.self) { corner in
            Circle()
                .fill(Color.white)
                .overlay(Circle().stroke(Color.orange, lineWidth: 3))
                .frame(width: 26, height: 26)
                .contentShape(Circle().inset(by: -14))
                .position(points[corner])
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            draggingCorner = corner
                            dragLocation = value.location
                            let normalized = CGPoint(
                                x: (value.location.x - frame.minX) / max(frame.width, 1),
                                y: (value.location.y - frame.minY) / max(frame.height, 1)
                            )
                            quad = quad.with(index: corner, point: normalized)
                        }
                        .onEnded { _ in draggingCorner = nil }
                )
        }
    }

    /// 拖动角点时左上角显示 2.5 倍局部放大镜。
    private func magnifier(image: UIImage, frame: CGRect, corner: Int) -> some View {
        let zoom: CGFloat = 2.5
        let size: CGFloat = 116
        let point = viewPoint(quad.points[corner], in: frame)
        let localX = (point.x - frame.minX) * zoom
        let localY = (point.y - frame.minY) * zoom
        return Image(uiImage: image)
            .resizable()
            .frame(width: frame.width * zoom, height: frame.height * zoom)
            .offset(x: size / 2 - localX, y: size / 2 - localY)
            .frame(width: size, height: size, alignment: .topLeading)
            .clipShape(Circle())
            .overlay(
                ZStack {
                    Circle().stroke(Color.white, lineWidth: 3)
                    Image(systemName: "plus")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(Color.orange)
                }
            )
            .shadow(radius: 6)
            .position(x: point.x < size * 1.6 ? frame.maxX - size / 2 : size / 2 + 12, y: size / 2 + 12)
            .allowsHitTesting(false)
    }

    // MARK: - Actions

    private func autoDetect() async {
        guard let image = current else { return }
        detecting = true
        let detected = await DocumentImageProcessor.detectQuad(in: image)
        quad = detected ?? .inset
        detecting = false
    }

    private func confirmCurrent() {
        guard let image = current else { return }
        processing = true
        let selected = quad
        Task {
            let corrected = await Task.detached(priority: .userInitiated) {
                DocumentImageProcessor.perspectiveCorrect(image, quad: selected)
            }.value
            results.append(corrected)
            processing = false
            if index + 1 < images.count {
                index += 1
            } else {
                onComplete(results)
            }
        }
    }
}
