import Combine
import Foundation
import LocalAuthentication
import UIKit

/// 证件隐私锁：开启后查看证件类文档需通过 Face ID / Touch ID / 锁屏密码；
/// 切到后台超过 60 秒自动重新上锁。
@MainActor
final class BiometricLockManager: ObservableObject {
    static let shared = BiometricLockManager()

    private static let enabledKey = "snapocr.documents.idLock.enabled"
    private let relockInterval: TimeInterval = 60

    @Published private(set) var isLockEnabled: Bool
    @Published private(set) var isUnlocked = false
    @Published var lastError: String?

    private var backgroundedAt: Date?
    private var cancellables = Set<AnyCancellable>()

    private init() {
        isLockEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in
                Task { @MainActor in self?.backgroundedAt = Date() }
            }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
            .sink { [weak self] _ in
                Task { @MainActor in self?.handleForeground() }
            }
            .store(in: &cancellables)
    }

    /// 当前是否需要验证才能查看证件。
    var requiresUnlock: Bool { isLockEnabled && !isUnlocked }

    var biometryName: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return "锁屏密码"
        }
    }

    private func handleForeground() {
        guard let backgroundedAt else { return }
        if Date().timeIntervalSince(backgroundedAt) > relockInterval {
            isUnlocked = false
        }
        self.backgroundedAt = nil
    }

    /// 开启或关闭隐私锁（两种操作都需要先验证本人身份）。
    func setLockEnabled(_ enabled: Bool) async {
        guard enabled != isLockEnabled else { return }
        let reason = enabled ? "开启“我的文档”证件隐私锁" : "关闭“我的文档”证件隐私锁"
        guard await authenticate(reason: reason) else { return }
        isLockEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
        isUnlocked = enabled
    }

    /// 解锁证件查看；未开启隐私锁时直接返回 `true`。
    @discardableResult
    func unlock() async -> Bool {
        guard requiresUnlock else { return true }
        let ok = await authenticate(reason: "验证身份以查看证件文档")
        if ok { isUnlocked = true }
        return ok
    }

    func lockNow() {
        isUnlocked = false
    }

    private func authenticate(reason: String) async -> Bool {
        let context = LAContext()
        context.localizedCancelTitle = "取消"
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            lastError = "此设备未设置锁屏密码或生物识别，无法使用隐私锁。"
            return false
        }
        do {
            let ok = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            lastError = nil
            return ok
        } catch {
            let code = (error as? LAError)?.code
            if code != .userCancel && code != .appCancel && code != .systemCancel {
                lastError = "验证失败：\(error.localizedDescription)"
            }
            return false
        }
    }
}
