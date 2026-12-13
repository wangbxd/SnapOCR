import SwiftUI

@main
struct SnapOCRApp: App {
    init() {
        try? FileManager.default.removeItem(at: PhotoStudioView.historyRoot)
    }

    @State private var showSplash: Bool = true
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ZStack {
                ContentView()

                if showSplash {
                    SplashScreenView {
                        withAnimation(.easeInOut(duration: 0.35)) {
                            showSplash = false
                        }
                    }
                    .transition(.opacity)
                    .zIndex(1)
                }
            }
            .task {
                await AgentPolicyStore.shared.refreshIfNeeded()
                await EvalSampleService.shared.refreshInviteStatus()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    Task {
                        await AgentPolicyStore.shared.refreshIfNeeded()
                        await EvalSampleService.shared.refreshInviteStatus()
                    }
                }
            }
        }
    }
}
