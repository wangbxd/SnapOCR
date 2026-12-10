import SwiftUI

struct SplashScreenView: View {
    let onFinish: () -> Void

    @State private var remainingSeconds: Int = 3
    @State private var textOpacity: Double = 0.0
    @State private var countdownTask: Task<Void, Never>?

    var body: some View {
        GeometryReader { geometry in
            let heroHeight = geometry.size.height * 0.82
            let footerHeight = geometry.size.height * 0.18

            VStack(spacing: 0) {
                // Upper 82%: Full-bleed luxury visual artwork + poetic headline + Skip countdown
                ZStack(alignment: .top) {
                    Image("SplashHero")
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: heroHeight)
                        .clipped()

                    // Subtle dark scrim at top for crisp white typography readability
                    LinearGradient(
                        colors: [Color.black.opacity(0.45), Color.black.opacity(0.05), Color.clear],
                        startPoint: .top,
                        endPoint: .center
                    )
                    .frame(width: geometry.size.width, height: heroHeight)

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Spacer()
                            Button {
                                finishNow()
                            } label: {
                                Text("跳过 \(remainingSeconds)s")
                                    .font(.caption)
                                    .fontWeight(.medium)
                                    .foregroundStyle(Color.white)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 6)
                                    .background(Color.black.opacity(0.38), in: Capsule())
                                    .overlay(
                                        Capsule()
                                            .stroke(Color.white.opacity(0.25), lineWidth: 0.8)
                                    )
                            }
                        }
                        .padding(.top, geometry.safeAreaInsets.top + 12)
                        .padding(.horizontal, 20)

                        Spacer()
                            .frame(height: 32)

                        VStack(alignment: .leading, spacing: 8) {
                            Text("定格光影，文字随心而变")
                                .font(.system(size: 26, weight: .light, design: .serif))
                                .tracking(2)
                                .foregroundStyle(Color.white)
                                .shadow(color: Color.black.opacity(0.35), radius: 8, x: 0, y: 2)

                            Text("CAPTURE · RECOGNIZE · REIMAGINE")
                                .font(.system(size: 11, weight: .medium, design: .rounded))
                                .tracking(3)
                                .foregroundStyle(Color.white.opacity(0.78))
                        }
                        .padding(.horizontal, 28)
                        .opacity(textOpacity)

                        Spacer()
                    }
                    .frame(width: geometry.size.width, height: heroHeight)
                }

                // Bottom 18%: Pure white brand footer (AppIcon + App Name)
                ZStack {
                    Color.white
                    HStack(spacing: 14) {
                        Image("BrandLogo")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 44, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .shadow(color: Color.black.opacity(0.12), radius: 6, x: 0, y: 2)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("拍照识字")
                                .font(.system(size: 21, weight: .bold))
                                .foregroundStyle(Color(red: 0.12, green: 0.14, blue: 0.18))
                            Text("SnapOCR · AI 识图修字")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Color.gray)
                        }
                    }
                    .padding(.bottom, max(8, geometry.safeAreaInsets.bottom * 0.4))
                }
                .frame(width: geometry.size.width, height: footerHeight)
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
