import SwiftUI

struct SplashScreenView: View {
    let onFinish: () -> Void

    @State private var remainingSeconds: Int = 3
    @State private var textOpacity: Double = 0.0
    @State private var countdownTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            // Full-bleed solid white base prevents any underlying view from peeking at the bottom safe area
            Color.white.ignoresSafeArea()

            GeometryReader { geometry in
                let totalHeight = geometry.size.height + geometry.safeAreaInsets.top + geometry.safeAreaInsets.bottom
                let heroHeight = totalHeight * 0.80
                let footerHeight = totalHeight * 0.20

                VStack(spacing: 0) {
                    // Upper 80%: Full-bleed luxury visual artwork + poetic headline + Skip countdown
                    ZStack(alignment: .top) {
                        Image("SplashHero")
                            .resizable()
                            .scaledToFill()
                            .frame(width: geometry.size.width, height: heroHeight)
                            .clipped()

                        LinearGradient(
                            colors: [Color.black.opacity(0.45), Color.black.opacity(0.05), Color.clear],
                            startPoint: .top,
                            endPoint: .center
                        )
                        .frame(width: geometry.size.width, height: heroHeight)

                        VStack(alignment: .leading, spacing: 8) {
                            Spacer()
                                .frame(height: max(geometry.safeAreaInsets.top, 52) + 28)

                            VStack(alignment: .leading, spacing: 8) {
                                Text("定格灵感，探索智能视界")
                                    .font(.system(size: 26, weight: .light, design: .serif))
                                    .tracking(2)
                                    .foregroundStyle(Color.white)
                                    .shadow(color: Color.black.opacity(0.35), radius: 8, x: 0, y: 2)

                                Text("CAPTURE · CREATE · IMAGINE")
                                    .font(.system(size: 11, weight: .medium, design: .rounded))
                                    .tracking(3)
                                    .foregroundStyle(Color.white.opacity(0.78))
                            }
                            .padding(.horizontal, 28)
                            .opacity(textOpacity)

                            Spacer()

                            HStack {
                                Spacer()
                                Button {
                                    finishNow()
                                } label: {
                                    HStack(spacing: 6) {
                                        Text("跳过")
                                            .font(.subheadline.weight(.semibold))
                                        Text("\(remainingSeconds)s")
                                            .font(.subheadline.monospacedDigit().weight(.medium))
                                            .foregroundStyle(Color.white.opacity(0.85))
                                    }
                                    .foregroundStyle(Color.white)
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 10)
                                    .background(Color.black.opacity(0.52), in: Capsule())
                                    .overlay(
                                        Capsule()
                                            .stroke(Color.white.opacity(0.42), lineWidth: 1)
                                    )
                                    .shadow(color: Color.black.opacity(0.3), radius: 8, x: 0, y: 4)
                                    .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 22)
                            .padding(.bottom, 22)
                        }
                        .frame(width: geometry.size.width, height: heroHeight)
                    }

                    // Bottom 20%: Clean edge-to-edge white brand footer
                    ZStack {
                        Color.white
                        HStack(spacing: 14) {
                            Image("BrandLogo")
                                .resizable()
                                .scaledToFit()
                                .frame(width: 46, height: 46)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .shadow(color: Color.black.opacity(0.12), radius: 6, x: 0, y: 2)

                            VStack(alignment: .leading, spacing: 3) {
                                Text("SnapOCR")
                                    .font(.system(size: 21, weight: .bold))
                                    .foregroundStyle(Color(red: 0.12, green: 0.14, blue: 0.18))
                                Text("AI 视觉与智能工具箱")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Color.gray)
                            }
                        }
                        .padding(.bottom, geometry.safeAreaInsets.bottom * 0.45)
                    }
                    .frame(width: geometry.size.width, height: footerHeight)
                }
            }
            .ignoresSafeArea()
        }
        .onAppear {
            withAnimation(.easeOut(duration: 0.8)) {
                textOpacity = 1.0
            }
            startCountdown()
        }
        .onDisappear {
            countdownTask?.cancel()
        }
    }

    private func startCountdown() {
        countdownTask?.cancel()
        countdownTask = Task {
            for next in stride(from: 2, through: 1, by: -1) {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    remainingSeconds = next
                }
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                onFinish()
            }
        }
    }

    private func finishNow() {
        countdownTask?.cancel()
        onFinish()
    }
}
