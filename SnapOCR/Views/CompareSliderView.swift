import SwiftUI
import UIKit

enum HapticFeedback {
    static func light() {
        let gen = UIImpactFeedbackGenerator(style: .light)
        gen.impactOccurred()
    }

    static func medium() {
        let gen = UIImpactFeedbackGenerator(style: .medium)
        gen.impactOccurred()
    }

    static func success() {
        let gen = UINotificationFeedbackGenerator()
        gen.notificationOccurred(.success)
    }
}

/// Interactive Before / After wipe comparison slider for Darkroom Studio
struct CompareSliderView: View {
    let originalImage: UIImage
    let editedImage: UIImage

    @State private var splitRatio: CGFloat = 0.5

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let height = geo.size.height
            let dividerX = width * splitRatio

            ZStack {
                // Full Edited Image (Right side)
                Image(uiImage: editedImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: width, height: height)

                // Clipped Original Image (Left side)
                Image(uiImage: originalImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: width, height: height)
                    .mask(
                        HStack(spacing: 0) {
                            Rectangle()
                                .frame(width: max(0, dividerX))
                            Spacer(minLength: 0)
                        }
                    )

                // Glowing Vertical Divider Line + Handle Knob
                ZStack {
                    Rectangle()
                        .fill(Color.white)
                        .frame(width: 2, height: height)
                        .shadow(color: Color.cyan.opacity(0.85), radius: 6, x: 0, y: 0)

                    Circle()
                        .fill(Color.white)
                        .frame(width: 36, height: 36)
                        .shadow(color: Color.black.opacity(0.35), radius: 6, x: 0, y: 2)
                        .overlay(
                            Image(systemName: "arrow.left.and.right")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(Color(red: 0.12, green: 0.20, blue: 0.40))
                        )
                }
                .position(x: dividerX, y: height * 0.5)

                // Corner Labels
                VStack {
                    HStack {
                        Text("原图")
                            .font(.caption2)
                            .fontWeight(.semibold)
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.55), in: Capsule())

                        Spacer()

                        Text("修后")
                            .font(.caption2)
                            .fontWeight(.semibold)
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.blue.opacity(0.75), in: Capsule())
                    }
                    .padding(12)
                    Spacer()
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let next = (value.location.x / max(1, width)).clamped(to: 0.05...0.95)
                        if (splitRatio < 0.5 && next >= 0.5) || (splitRatio > 0.5 && next <= 0.5) {
                            HapticFeedback.light()
                        }
                        splitRatio = next
                    }
            )
        }
    }
}

/// Futuristic cyan-blue laser scanning animation overlay during OCR recognition
struct ScanLaserOverlay: View {
    let statusText: String
    @State private var scanPosition: CGFloat = 0.0

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.opacity(0.28)

                // Scanning beam + glowing trail
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [Color.clear, Color.cyan.opacity(0.38)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 54)

                    Rectangle()
                        .fill(
                            LinearGradient(
                                colors: [Color.cyan.opacity(0.3), Color.white, Color.cyan.opacity(0.3)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(height: 2.5)
                        .shadow(color: Color.cyan, radius: 10, x: 0, y: 0)
                }
                .offset(y: (scanPosition - 0.5) * (geo.size.height - 60))

                // Floating glass status pill
                VStack {
                    Spacer()
                    HStack(spacing: 8) {
                        ProgressView()
                            .tint(Color.cyan)
                            .scaleEffect(0.85)
                        Text(statusText)
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundStyle(Color.white)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(Color.black.opacity(0.68), in: Capsule())
                    .overlay(
                        Capsule().stroke(Color.cyan.opacity(0.45), lineWidth: 1)
                    )
                    .padding(.bottom, 22)
                }
            }
            .onAppear {
                withAnimation(.easeInOut(duration: 1.35).repeatForever(autoreverses: true)) {
                    scanPosition = 1.0
                }
            }
        }
    }
}

/// Reusable animated linear progress bar for all AI requests (image edit, translation, text actions, model probing).
struct AIProgressBarView: View {
    let title: String
    var estimatedSeconds: Double = 14
    var explicitProgress: Double? = nil
    var darkSurface: Bool = false
    var onCancel: (() -> Void)? = nil

    @State private var elapsed: Double = 0
    @State private var timerTask: Task<Void, Never>?

    private var displayedProgress: Double {
        if let explicitProgress {
            return min(max(explicitProgress, 0.02), 1.0)
        }
        // Smooth asymptotic curve approaching 94% over estimatedSeconds
        let k = max(estimatedSeconds, 4.0) / 2.2
        return min(0.94, max(0.05, 1.0 - exp(-elapsed / k)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(darkSurface ? Color.white : Color.primary)
                    .lineLimit(2)
                Spacer(minLength: 6)
                Text("\(Int(displayedProgress * 100))% · \(Int(elapsed))s")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(darkSurface ? Color.white.opacity(0.8) : Color.secondary)
            }

            ProgressView(value: displayedProgress, total: 1.0)
                .progressViewStyle(.linear)
                .tint(darkSurface ? Color.cyan : Color.accentColor)

            if let onCancel {
                HStack {
                    Spacer()
                    Button(role: .destructive, action: onCancel) {
                        Text("取消")
                            .font(.caption2)
                            .fontWeight(.semibold)
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 5)
                            .background(Color.red.opacity(0.85), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
                .padding(.top, 2)
            }
        }
        .padding(12)
        .background(
            darkSurface ? Color.black.opacity(0.72) : Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .onAppear {
            elapsed = 0
            timerTask?.cancel()
            timerTask = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    guard !Task.isCancelled else { break }
                    await MainActor.run {
                        elapsed += 0.25
                    }
                }
            }
        }
        .onDisappear {
            timerTask?.cancel()
            timerTask = nil
        }
    }
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
