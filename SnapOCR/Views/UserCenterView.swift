import AVFoundation
import Combine
import PhotosUI
import SwiftUI

private enum AuthPageMode: String, CaseIterable, Identifiable {
    case login = "密码登录"
    case register = "注册 / 重置密码"

    var id: String { rawValue }
}

struct UserCenterView: View {
    @ObservedObject var authManager: AuthManager
    @ObservedObject private var documentStore = DocumentVaultStore.shared
    @ObservedObject private var biometricLock = BiometricLockManager.shared
    var embeddedInTab: Bool = false
    @Environment(\.dismiss) private var dismiss

    @State private var pageMode: AuthPageMode = .login
    @State private var loginMethod: AuthLoginMethod = .email
    private var phoneAuthEnabled: Bool {
        Bundle.main.object(forInfoDictionaryKey: "SnapOCRPhoneAuthEnabled") as? String == "true"
    }
    @State private var identifierInput: String = ""
    @State private var passwordInput: String = ""
    @State private var confirmPasswordInput: String = ""
    @State private var codeInput: String = ""
    @State private var nicknameInput: String = ""
    @State private var agreedToTerms: Bool = true
    @State private var countdownSeconds: Int = 0
    @State private var countdownTask: Task<Void, Never>?

    @State private var isBusy: Bool = false
    @State private var errorMessage: String?
    @State private var infoMessage: String?

    @State private var showEditNicknameAlert: Bool = false
    @State private var editNicknameDraft: String = ""
    @State private var selectedAvatarItem: PhotosPickerItem?
    @State private var isUpdatingProfile: Bool = false
    @State private var showDeleteConfirm: Bool = false
    @State private var showLogoutConfirm: Bool = false
    @State private var showVIPDetailSheet: Bool = false
    @State private var showMoodMusicDropdown: Bool = false
    @State private var currentMood: UserMoodTag?
    @State private var sharedSong: SharedSongItem?
    @State private var customMoodInput: String = ""
    @State private var installedMusicApps: [InstalledMusicApp] = []
    @State private var musicImportStatus: String?
    @State private var isImportingSong: Bool = false
    @State private var waitingForMusicReturn: Bool = false
    @StateObject private var musicPlayer = InlineMusicPlayer.shared
    @ObservedObject private var policyStore = AgentPolicyStore.shared
    @ObservedObject private var evalService = EvalSampleService.shared
    @Environment(\.scenePhase) private var scenePhase

    private let brandGradient = LinearGradient(
        colors: [Color(red: 0.36, green: 0.28, blue: 0.96), Color(red: 0.14, green: 0.56, blue: 0.98)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    var body: some View {
        NavigationStack {
            ScrollView {
                if let user = authManager.currentUser {
                    loggedInView(user: user)
                } else {
                    authBrandView
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color(.systemGroupedBackground))
            .navigationTitle(authManager.isLoggedIn ? "我的" : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if authManager.isLoggedIn {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            showVIPDetailSheet = true
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "crown.fill")
                                    .font(.system(size: 11, weight: .bold))
                                Text("VIP")
                                    .font(.system(size: 12, weight: .heavy, design: .rounded))
                            }
                            .foregroundStyle(Color(red: 0.22, green: 0.14, blue: 0.02))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                LinearGradient(
                                    colors: [Color(red: 1.0, green: 0.88, blue: 0.42), Color(red: 0.92, green: 0.68, blue: 0.18)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                in: Capsule()
                            )
                            .shadow(color: Color.orange.opacity(0.28), radius: 4, x: 0, y: 2)
                        }
                        .buttonStyle(.plain)
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("确认") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                    .fontWeight(.semibold)
                }
                if !embeddedInTab {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
            }
            .sheet(isPresented: $showVIPDetailSheet) {
                VIPMembershipDetailSheet(currentTier: authManager.currentUser?.tier ?? .free)
            }
            .onAppear {
                loadSocialState(for: authManager.currentUser?.id)
                installedMusicApps = InstalledMusicApp.detectInstalled()
            }
            .onChange(of: authManager.currentUser?.id) { _, newID in
                loadSocialState(for: newID)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active, waitingForMusicReturn {
                    waitingForMusicReturn = false
                    importSongFromClipboard(silentIfEmpty: true)
                }
            }
            .alert("提示", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("确定", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .alert("修改昵称", isPresented: $showEditNicknameAlert) {
                TextField("输入新昵称", text: $editNicknameDraft)
                Button("取消", role: .cancel) {}
                Button("保存") {
                    let draft = editNicknameDraft
                    isUpdatingProfile = true
                    Task {
                        do {
                            try await authManager.updateNickname(draft)
                            await MainActor.run {
                                isUpdatingProfile = false
                                HapticFeedback.success()
                            }
                        } catch {
                            await MainActor.run {
                                isUpdatingProfile = false
                                errorMessage = error.localizedDescription
                            }
                        }
                    }
                }
            }
            .onChange(of: selectedAvatarItem) { _, newItem in
                guard let newItem else { return }
                isUpdatingProfile = true
                Task {
                    defer {
                        Task { @MainActor in
                            selectedAvatarItem = nil
                            isUpdatingProfile = false
                        }
                    }
                    do {
                        guard let data = try await newItem.loadTransferable(type: Data.self),
                              let image = UIImage(data: data) else {
                            await MainActor.run { errorMessage = "无法读取所选图片，请换一张重试。" }
                            return
                        }
                        try await authManager.updateAvatar(image)
                        await MainActor.run { HapticFeedback.success() }
                    } catch {
                        await MainActor.run { errorMessage = error.localizedDescription }
                    }
                }
            }
            .confirmationDialog("确定要退出登录吗？", isPresented: $showLogoutConfirm, titleVisibility: .visible) {
                Button("退出登录", role: .destructive) {
                    authManager.signOut()
                }
                Button("取消", role: .cancel) {}
            }
            .confirmationDialog(
                "注销账号将永久清除云端偏好、作品画廊、头像、已贡献样本与本地登录凭证，且无法恢复，确认注销？",
                isPresented: $showDeleteConfirm,
                titleVisibility: .visible
            ) {
                Button("确认永久注销并清理云端数据", role: .destructive) {
                    isBusy = true
                    Task {
                        do {
                            try await authManager.deleteAccountAndCloudData()
                            await MainActor.run {
                                isBusy = false
                                infoMessage = "云端数据与账号凭证已安全注销"
                            }
                        } catch {
                            await MainActor.run {
                                isBusy = false
                                errorMessage = error.localizedDescription
                            }
                        }
                    }
                }
                Button("取消", role: .cancel) {}
            }
            .onDisappear {
                countdownTask?.cancel()
            }
        }
    }

    // MARK: - Branded Login / Register View (3D Icon Hero + Glass Card)

    private var authBrandView: some View {
        VStack(spacing: 22) {
            // Hero 3D Mascot Icon with Soft Ambient Halo
            VStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [Color.purple.opacity(0.35), Color.blue.opacity(0.12), Color.clear],
                                center: .center,
                                startRadius: 10,
                                endRadius: 68
                            )
                        )
                        .frame(width: 130, height: 130)

                    Image("BrandLogo")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 82, height: 82)
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .shadow(color: Color.indigo.opacity(0.32), radius: 14, x: 0, y: 8)
                }

                VStack(spacing: 4) {
                    Text(pageMode == .login ? "欢迎回到 SnapOCR" : "创建 SnapOCR 账号")
                        .font(.title2)
                        .fontWeight(.bold)
                    Text("AI 视觉与智能工具箱 · 多端云账号互通")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 8)

            // Main Auth Card
            VStack(spacing: 16) {
                // Google One-Tap OAuth Button
                Button {
                    HapticFeedback.light()
                    submitGoogleLogin()
                } label: {
                    HStack(spacing: 10) {
                        ZStack {
                            Circle()
                                .fill(Color.white)
                                .frame(width: 24, height: 24)
                            Text("G")
                                .font(.system(size: 14, weight: .black, design: .rounded))
                                .foregroundStyle(
                                    LinearGradient(
                                        colors: [Color.red, Color.orange, Color.green, Color.blue],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                        }
                        if isBusy {
                            ProgressView().tint(Color.primary)
                        } else {
                            Text("使用 Google 账号一键登录")
                                .font(.subheadline)
                                .fontWeight(.semibold)
                                .foregroundStyle(Color.primary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                    )
                }
                .disabled(isBusy)

                HStack(spacing: 10) {
                    Rectangle().fill(Color.secondary.opacity(0.22)).frame(height: 0.8)
                    Text(phoneAuthEnabled ? "或使用邮箱 / 手机号" : "或使用邮箱账号")
                        .font(.caption2)
                        .foregroundStyle(Color.secondary)
                    Rectangle().fill(Color.secondary.opacity(0.22)).frame(height: 0.8)
                }

                if phoneAuthEnabled {
                    HStack(spacing: 8) {
                        methodPill(title: "邮箱", icon: "envelope", method: .email)
                        methodPill(title: "手机号", icon: "phone", method: .phone)
                    }
                    .disabled(isBusy)
                }

                Picker("模式", selection: $pageMode) {
                    ForEach(AuthPageMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: pageMode) { _ in
                    codeInput = ""
                    passwordInput = ""
                    confirmPasswordInput = ""
                    errorMessage = nil
                    infoMessage = nil
                }

                styledInputField(
                    icon: loginMethod == .phone ? "phone" : "envelope",
                    placeholder: loginMethod.placeholder,
                    text: $identifierInput,
                    keyboard: loginMethod == .phone ? .phonePad : .emailAddress
                )

                if pageMode == .login {
                    styledSecureField(icon: "lock", placeholder: "请输入登录密码", text: $passwordInput)

                    Button {
                        HapticFeedback.light()
                        submitPasswordLogin()
                    } label: {
                        HStack {
                            Spacer()
                            if isBusy {
                                ProgressView().tint(Color.white)
                            } else {
                                Text("立即登录")
                                    .font(.headline)
                                    .foregroundStyle(Color.white)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 14)
                        .background(brandGradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .disabled(isBusy || identifierInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || passwordInput.count < 6)
                    .opacity((isBusy || identifierInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || passwordInput.count < 6) ? 0.55 : 1.0)

                    HStack {
                        Button("还没有账号？去注册") {
                            withAnimation { pageMode = .register }
                        }
                        .font(.caption)
                        .fontWeight(.medium)

                        Spacer()

                        Button("忘记密码？") {
                            withAnimation { pageMode = .register }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .padding(.top, 2)
                } else {
                    HStack(spacing: 10) {
                        styledInputField(
                            icon: "number",
                            placeholder: "6 位验证码",
                            text: $codeInput,
                            keyboard: .numberPad
                        )

                        Button {
                            HapticFeedback.light()
                            sendOTP()
                        } label: {
                            Text(countdownSeconds > 0 ? "\(countdownSeconds)s" : "获取验证码")
                                .font(.caption)
                                .fontWeight(.semibold)
                                .foregroundStyle(Color.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 14)
                                .background(
                                    (countdownSeconds > 0 || identifierInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                    ? Color.gray.opacity(0.45)
                                    : Color.blue,
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                )
                        }
                        .disabled(isBusy || countdownSeconds > 0 || identifierInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    styledSecureField(icon: "lock", placeholder: "设置登录密码（至少 6 位）", text: $passwordInput)
                    styledSecureField(icon: "checkmark.shield", placeholder: "再次确认登录密码", text: $confirmPasswordInput)
                    styledInputField(icon: "person", placeholder: "昵称（选填）", text: $nicknameInput, keyboard: .default)

                    if let hint = authManager.lastDemoCodeHint {
                        Text(hint)
                            .font(.caption)
                            .foregroundStyle(Color.blue)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Toggle(isOn: $agreedToTerms) {
                        Text("我已阅读并同意《用户协议》与《隐私政策》")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Button {
                        HapticFeedback.light()
                        submitRegisterAndSetPassword()
                    } label: {
                        HStack {
                            Spacer()
                            if isBusy {
                                ProgressView().tint(Color.white)
                            } else {
                                Text("验证并完成注册 / 设置密码")
                                    .font(.headline)
                                    .foregroundStyle(Color.white)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 14)
                        .background(brandGradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .disabled(
                        isBusy ||
                        !agreedToTerms ||
                        codeInput.trimmingCharacters(in: .whitespacesAndNewlines).count != 6 ||
                        passwordInput.count < 6 ||
                        confirmPasswordInput.count < 6
                    )
                    .opacity(
                        (isBusy || !agreedToTerms || codeInput.trimmingCharacters(in: .whitespacesAndNewlines).count != 6 || passwordInput.count < 6 || confirmPasswordInput.count < 6)
                        ? 0.55 : 1.0
                    )
                }

                if let info = infoMessage {
                    Text(info)
                        .font(.caption)
                        .foregroundStyle(Color.green)
                }
            }
            .padding(20)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .shadow(color: Color.black.opacity(0.05), radius: 12, x: 0, y: 4)
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 28)
    }

    // MARK: - Luxury Black-Gold VIP Logged-In Profile View

    private func loggedInView(user: UserProfile) -> some View {
        VStack(spacing: 18) {
            // Black-Gold Luxury Membership Card
            ZStack(alignment: .topTrailing) {
                LinearGradient(
                    colors: [
                        Color(red: 0.08, green: 0.09, blue: 0.13),
                        Color(red: 0.16, green: 0.15, blue: 0.22),
                        Color(red: 0.10, green: 0.11, blue: 0.16)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color(red: 0.95, green: 0.78, blue: 0.42).opacity(0.28), Color.clear],
                            center: .center,
                            startRadius: 5,
                            endRadius: 95
                        )
                    )
                    .frame(width: 180, height: 180)
                    .offset(x: 40, y: -40)

                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 14) {
                        PhotosPicker(selection: $selectedAvatarItem, matching: .images) {
                            ZStack(alignment: .bottomTrailing) {
                                Group {
                                    if let avatar = authManager.avatarImage {
                                        Image(uiImage: avatar)
                                            .resizable()
                                            .scaledToFill()
                                    } else {
                                        Image("BrandLogo")
                                            .resizable()
                                            .scaledToFit()
                                    }
                                }
                                .frame(width: 58, height: 58)
                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .stroke(Color(red: 0.95, green: 0.80, blue: 0.48).opacity(0.7), lineWidth: 1.5)
                                )

                                Image(systemName: "camera.fill")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(Color.white)
                                    .padding(4)
                                    .background(Color.black.opacity(0.72), in: Circle())
                                    .overlay(Circle().stroke(Color.white.opacity(0.6), lineWidth: 1))
                                    .offset(x: 4, y: 4)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(isUpdatingProfile)

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(user.nickname)
                                    .font(.title3)
                                    .fontWeight(.bold)
                                    .foregroundStyle(Color.white)

                                Button {
                                    showVIPDetailSheet = true
                                } label: {
                                    HStack(spacing: 3) {
                                        Image(systemName: "crown.fill")
                                            .font(.system(size: 9, weight: .bold))
                                        Text("VIP")
                                            .font(.system(size: 10, weight: .heavy, design: .rounded))
                                    }
                                    .foregroundStyle(Color(red: 0.20, green: 0.13, blue: 0.02))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 3)
                                    .background(
                                        LinearGradient(
                                            colors: [Color(red: 1.0, green: 0.88, blue: 0.44), Color(red: 0.90, green: 0.66, blue: 0.18)],
                                            startPoint: .leading,
                                            endPoint: .trailing
                                        ),
                                        in: Capsule()
                                    )
                                }
                                .buttonStyle(.plain)
                            }

                            Text(user.displayAccount)
                                .font(.caption)
                                .foregroundStyle(Color.white.opacity(0.72))

                            HStack(spacing: 4) {
                                Image(systemName: "checkmark.seal.fill")
                                    .font(.caption2)
                                    .foregroundStyle(Color(red: 0.35, green: 0.92, blue: 0.62))
                                Text("云端安全认证 · 支持密码直登")
                                    .font(.caption2)
                                    .foregroundStyle(Color.white.opacity(0.78))
                            }
                        }
                        Spacer()
                    }

                    Divider().background(Color.white.opacity(0.15))

                    HStack(spacing: 8) {
                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                showMoodMusicDropdown.toggle()
                            }
                            if showMoodMusicDropdown {
                                installedMusicApps = InstalledMusicApp.detectInstalled()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Text(currentMood?.emoji ?? "✨")
                                    .font(.caption)
                                Text(moodAndSongCapsuleTitle)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Color.white)
                                    .lineLimit(1)
                                Image(systemName: showMoodMusicDropdown ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(Color.white.opacity(0.75))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(.plain)

                        if let song = sharedSong, let previewURL = song.validPreviewURL {
                            let isPlayingThis = musicPlayer.isPlaying && musicPlayer.currentURL == previewURL
                            Button {
                                musicPlayer.toggle(url: previewURL, title: song.title)
                                HapticFeedback.light()
                            } label: {
                                Image(systemName: isPlayingThis ? "pause.fill" : "play.fill")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(isPlayingThis ? Color(red: 0.16, green: 0.11, blue: 0.02) : Color.white)
                                    .frame(width: 26, height: 26)
                                    .background(
                                        isPlayingThis
                                            ? Color(red: 1.0, green: 0.86, blue: 0.42)
                                            : Color.white.opacity(0.18),
                                        in: Circle()
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(isPlayingThis ? "暂停音乐" : "播放音乐")
                        }

                        if let song = sharedSong {
                            ShareLink(item: song.shareMessage(mood: currentMood, nickname: user.nickname)) {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(Color.white)
                                    .frame(width: 26, height: 26)
                                    .background(Color.white.opacity(0.16), in: Circle())
                            }
                            .buttonStyle(.plain)
                        }

                        Spacer()
                        Button {
                            editNicknameDraft = user.nickname
                            showEditNicknameAlert = true
                        } label: {
                            Text("改昵称")
                                .font(.caption2)
                                .fontWeight(.semibold)
                                .foregroundStyle(Color.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color.white.opacity(0.16), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(20)
            }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(Color(red: 0.95, green: 0.80, blue: 0.48).opacity(0.38), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.22), radius: 14, x: 0, y: 8)

            // Inline Dropdown Panel for Mood & Shared Music (no new page!)
            if showMoodMusicDropdown {
                moodAndMusicDropdownPanel(user: user)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            // Profile & Preference Settings Card
            VStack(spacing: 0) {
                NavigationLink {
                    DocumentVaultView()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "doc.viewfinder")
                            .foregroundStyle(Color.orange)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("我的文档")
                                .foregroundStyle(.primary)
                            Text("扫描件归档、证件 1:1 拼版与防盗用水印")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        HStack(spacing: 4) {
                            if biometricLock.isLockEnabled {
                                Image(systemName: "lock.fill")
                                    .font(.caption2)
                                    .foregroundStyle(Color.orange)
                            }
                            Text("\(documentStore.visibleDocuments(for: user.id).count) 份")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(16)
                }

                Divider().padding(.leading, 48)

                NavigationLink {
                    UserProfileDetailView(
                        authManager: authManager,
                        onEditNickname: {
                            editNicknameDraft = user.nickname
                            showEditNicknameAlert = true
                        }
                    )
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "person.text.rectangle")
                            .foregroundStyle(Color.cyan)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("个人资料")
                                .foregroundStyle(.primary)
                            Text("查看账号 ID、绑定手机/邮箱与认证详情")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(16)
                }

                Divider().padding(.leading, 48)

                PhotosPicker(selection: $selectedAvatarItem, matching: .images) {
                    HStack(spacing: 12) {
                        Image(systemName: "person.crop.circle.badge.plus")
                            .foregroundStyle(Color.indigo)
                            .frame(width: 22)
                        Text("修改头像")
                            .foregroundStyle(.primary)
                        Spacer()
                        if isUpdatingProfile {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("云端同步")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(16)
                }
                .disabled(isUpdatingProfile)

                Divider().padding(.leading, 48)

                Button {
                    editNicknameDraft = user.nickname
                    showEditNicknameAlert = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "pencil.line")
                            .foregroundStyle(Color.blue)
                            .frame(width: 22)
                        Text("修改昵称")
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(user.nickname)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(16)
                }
                .disabled(isUpdatingProfile)

                if user.isCloudVerified && authManager.backendMode == .supabaseCloud {
                    Divider().padding(.leading, 48)

                    NavigationLink {
                        PersonalPreferenceSettingsView(auth: authManager).id(user.id)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "slider.horizontal.3")
                                .foregroundStyle(Color.purple)
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("修图偏好与同步")
                                    .foregroundStyle(.primary)
                                Text("默认引擎、模型、字体与云端多设备同步")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(authManager.accountEditPreferences?.enabled == true ? "已开启" : "未开启")
                                .font(.caption)
                                .foregroundStyle(authManager.accountEditPreferences?.enabled == true ? Color.green : Color.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(16)
                    }

                    Divider().padding(.leading, 48)

                    NavigationLink {
                        OfflineEngineSettingsView()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "cpu")
                                .foregroundStyle(Color.indigo)
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("离线引擎与字体包管理")
                                    .foregroundStyle(.primary)
                                Text("按需下载 LaMa 高级离线消除与 3500 字印刷体子集")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(OfflineNeuralEngine.shared.isModelInstalled ? "已就绪" : "按需下载")
                                .font(.caption)
                                .foregroundStyle(OfflineNeuralEngine.shared.isModelInstalled ? Color.green : Color.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(16)
                    }

                    Divider().padding(.leading, 48)

                    NavigationLink {
                        MyContributionsView()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "doc.badge.plus")
                                .foregroundStyle(Color.teal)
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("我的贡献记录")
                                    .foregroundStyle(.primary)
                                Text("申请贡献资格、查看样本状态或一键撤回")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(evalService.inviteStatus.invited ? "已受邀" : (evalService.inviteStatus.requestStatus == "pending" ? "审核中" : "可申请"))
                                .font(.caption)
                                .foregroundStyle(evalService.inviteStatus.invited ? Color.teal : Color.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(16)
                    }

                    if evalService.inviteStatus.isAdmin {
                        Divider().padding(.leading, 48)

                        NavigationLink {
                            AdminConsoleView()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "shield.lefthalf.filled.badge.checkmark")
                                    .foregroundStyle(Color.orange)
                                    .frame(width: 22)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("管理员控制台")
                                        .foregroundStyle(.primary)
                                    Text("审批贡献申请、查看 Agent 升级日志与候选策略 JSON")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("Admin")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(Color.orange)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.orange.opacity(0.14), in: Capsule())
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(16)
                        }
                    }

                    Divider().padding(.leading, 48)

                    Button {
                        Task { await policyStore.refreshIfNeeded(force: true) }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "sparkles.rectangle.stack")
                                .foregroundStyle(Color.orange)
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("编排策略版本")
                                    .foregroundStyle(.primary)
                                Text("点击检查云端轻量策略热更新")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if policyStore.isRefreshing {
                                ProgressView().controlSize(.small)
                            } else {
                                Text(policyStore.activeVersionLabel)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(16)
                    }
                    .disabled(policyStore.isRefreshing)
                }
            }
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))

            // Account Security Card
            VStack(spacing: 0) {
                Button {
                    showLogoutConfirm = true
                } label: {
                    HStack {
                        Image(systemName: "rectangle.portrait.and.arrow.right")
                            .foregroundStyle(Color.blue)
                        Text("退出登录")
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(16)
                }

                Divider().padding(.leading, 44)

                Button {
                    showDeleteConfirm = true
                } label: {
                    HStack {
                        Image(systemName: "person.crop.circle.badge.xmark")
                            .foregroundStyle(Color.red)
                        Text("注销账号（永久删除账户数据）")
                            .foregroundStyle(Color.red)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(16)
                }
            }
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private var moodAndSongCapsuleTitle: String {
        switch (currentMood, sharedSong) {
        case (let mood?, let song?):
            return "\(mood.label) · 🎵 \(song.title)"
        case (let mood?, nil):
            return mood.label
        case (nil, let song?):
            return "🎵 \(song.title)"
        case (nil, nil):
            return "选心情与音乐"
        }
    }

    private func loadSocialState(for userID: String?) {
        guard let userID, !userID.isEmpty else {
            currentMood = nil
            sharedSong = nil
            musicPlayer.stop()
            return
        }
        currentMood = ProfileSocialStore.loadMood(for: userID)
        sharedSong = ProfileSocialStore.loadSong(for: userID)
    }

    private func moodAndMusicDropdownPanel(user: UserProfile) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("心情与音乐", systemImage: "sparkles")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        showMoodMusicDropdown = false
                    }
                } label: {
                    Text("收起")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            // 1. Mood quick chips
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], spacing: 8) {
                ForEach(UserMoodTag.presets) { preset in
                    let selected = currentMood == preset
                    Button {
                        let next: UserMoodTag? = selected ? nil : preset
                        currentMood = next
                        ProfileSocialStore.saveMood(next, for: user.id)
                        HapticFeedback.light()
                    } label: {
                        HStack(spacing: 4) {
                            Text(preset.emoji)
                            Text(preset.label)
                                .font(.caption.weight(selected ? .semibold : .regular))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .foregroundStyle(selected ? Color.white : Color.primary)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(selected ? Color.indigo : Color(.tertiarySystemGroupedBackground))
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            // Custom mood inline field
            HStack(spacing: 8) {
                TextField("自定义心情（如：下班听歌）", text: $customMoodInput)
                    .font(.caption)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .submitLabel(.done)
                Button("确定") {
                    let trimmed = customMoodInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    let tag = UserMoodTag(emoji: "✨", label: String(trimmed.prefix(12)))
                    currentMood = tag
                    ProfileSocialStore.saveMood(tag, for: user.id)
                    customMoodInput = ""
                    HapticFeedback.light()
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .tint(.indigo)
                .controlSize(.small)
                .disabled(customMoodInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            Divider()

            // 2. Shared song compact card (if any)
            if let song = sharedSong {
                HStack(spacing: 10) {
                    if let artURL = song.validArtworkURL {
                        AsyncImage(url: artURL) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Color(.tertiarySystemFill)
                        }
                        .frame(width: 42, height: 42)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    } else {
                        ZStack {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color.indigo.opacity(0.14))
                            Image(systemName: "music.note")
                                .foregroundStyle(Color.indigo)
                        }
                        .frame(width: 42, height: 42)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(song.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(song.artist.isEmpty ? "正在分享这首歌" : song.artist)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()

                    if let previewURL = song.validPreviewURL {
                        let isPlayingThis = musicPlayer.isPlaying && musicPlayer.currentURL == previewURL
                        Button {
                            musicPlayer.toggle(url: previewURL, title: song.title)
                            HapticFeedback.light()
                        } label: {
                            Image(systemName: isPlayingThis ? "pause.circle.fill" : "play.circle.fill")
                                .font(.title2)
                                .foregroundStyle(Color.indigo)
                        }
                        .buttonStyle(.plain)
                    }

                    ShareLink(item: song.shareMessage(mood: currentMood, nickname: user.nickname)) {
                        Image(systemName: "square.and.arrow.up.circle.fill")
                            .font(.title2)
                            .foregroundStyle(Color.indigo.opacity(0.85))
                    }
                    .buttonStyle(.plain)

                    if let url = song.validURL {
                        Link(destination: url) {
                            Image(systemName: "arrow.up.right.circle.fill")
                                .font(.title2)
                                .foregroundStyle(Color.secondary)
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        sharedSong = nil
                        musicPlayer.stop()
                        ProfileSocialStore.saveSong(nil, for: user.id)
                        musicImportStatus = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(Color.red.opacity(0.75))
                    }
                    .buttonStyle(.plain)
                }
                .padding(10)
                .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            // 3. Installed music apps + automatic clipboard import on return
            VStack(alignment: .leading, spacing: 8) {
                if !installedMusicApps.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(installedMusicApps) { app in
                                Button {
                                    waitingForMusicReturn = true
                                    musicImportStatus = "在\(app.displayName)复制歌曲链接后切回，将自动识别并匹配本地播放"
                                    if let url = app.launchURL {
                                        UIApplication.shared.open(url)
                                    }
                                } label: {
                                    Label("去\(app.displayName)选歌", systemImage: "music.note")
                                        .font(.caption.weight(.medium))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(Color.indigo.opacity(0.12), in: Capsule())
                                        .foregroundStyle(Color.indigo)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                Button {
                    importSongFromClipboard(silentIfEmpty: false)
                } label: {
                    HStack(spacing: 6) {
                        if isImportingSong {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "doc.on.clipboard")
                                .font(.caption)
                        }
                        Text(isImportingSong ? "正在识别歌曲并匹配本地播放…" : "自动识别刚复制的音乐链接")
                            .font(.caption.weight(.medium))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .foregroundStyle(Color.primary)
                }
                .buttonStyle(.plain)
                .disabled(isImportingSong)

                if let status = musicImportStatus {
                    Text(status)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: Color.black.opacity(0.06), radius: 10, x: 0, y: 4)
    }

    private func importSongFromClipboard(silentIfEmpty: Bool) {
        guard let raw = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let parsed = SharedMusicClipboardParser.parse(raw) else {
            if !silentIfEmpty {
                musicImportStatus = "剪贴板里还没有音乐链接，请先在 QQ音乐 / 网易云点「复制链接」后切回。"
            }
            return
        }

        let userID = authManager.currentUser?.id
        isImportingSong = true
        musicImportStatus = "正在解析歌曲信息并匹配本地播放音源…"

        Task {
            defer { Task { @MainActor in isImportingSong = false } }

            var resolvedTitle = parsed.title
            var resolvedArtist = parsed.artist

            // If we have a share URL, fetch HTML og:title / <title> to get accurate full song name & artist
            if !parsed.link.isEmpty,
               let remoteMeta = await SharedMusicClipboardParser.resolveLinkMetadata(urlString: parsed.link) {
                if !remoteMeta.title.isEmpty { resolvedTitle = remoteMeta.title }
                if !remoteMeta.artist.isEmpty { resolvedArtist = remoteMeta.artist }
            }

            var item = SharedSongItem(
                title: resolvedTitle,
                artist: resolvedArtist,
                link: parsed.link,
                note: ""
            )

            // Silently match playable preview audio stream (try title+artist first, then title only)
            let queries = [
                [resolvedTitle, resolvedArtist].filter { !$0.isEmpty }.joined(separator: " "),
                resolvedTitle
            ].filter { !$0.isEmpty }

            for query in queries {
                if let hit = try? await MusicSearchService.search(term: query).first {
                    item.previewURL = hit.previewUrl
                    item.artworkURL = hit.artworkUrl100
                    if item.artist.isEmpty { item.artist = hit.artistName }
                    break
                }
            }

            await MainActor.run {
                sharedSong = item
                if let userID { ProfileSocialStore.saveSong(item, for: userID) }
                if item.validPreviewURL != nil {
                    musicImportStatus = "已识别《\(item.title)》，可直接点击 ▶ 在 App 内播放！"
                    HapticFeedback.success()
                } else {
                    musicImportStatus = "已识别《\(item.title)》，暂未匹配到试听流，可点右上角跳转原音乐 App 播放。"
                }
            }
        }
    }

    // MARK: - Styled Input Helpers

    private func methodPill(title: String, icon: String, method: AuthLoginMethod) -> some View {
        let isSelected = loginMethod == method
        return Button {
            guard loginMethod != method else { return }
            loginMethod = method
            identifierInput = ""
            codeInput = ""
            passwordInput = ""
            confirmPasswordInput = ""
            errorMessage = nil
            infoMessage = nil
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.caption)
                Text(title)
                    .font(.caption)
                    .fontWeight(.semibold)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .background(
                isSelected ? Color.accentColor : Color(.tertiarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
        }
        .buttonStyle(.plain)
    }

    private func styledInputField(icon: String, placeholder: String, text: Binding<String>, keyboard: UIKeyboardType) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
                .frame(width: 20)
            TextField(placeholder, text: text)
                .keyboardType(keyboard)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func styledSecureField(icon: String, placeholder: String, text: Binding<String>) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
                .frame(width: 20)
            SecureField(placeholder, text: text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Actions

    private func submitGoogleLogin() {
        isBusy = true
        errorMessage = nil
        infoMessage = nil
        Task {
            do {
                try await authManager.signInWithGoogle()
                await MainActor.run {
                    isBusy = false
                    HapticFeedback.success()
                }
            } catch AuthError.oauthCancelled {
                await MainActor.run {
                    isBusy = false
                }
            } catch {
                await MainActor.run {
                    isBusy = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func submitPasswordLogin() {
        isBusy = true
        errorMessage = nil
        infoMessage = nil
        Task {
            do {
                try await authManager.signInWithPassword(
                    method: loginMethod,
                    rawIdentifier: identifierInput,
                    password: passwordInput
                )
                await MainActor.run {
                    isBusy = false
                    passwordInput = ""
                    HapticFeedback.success()
                }
            } catch {
                await MainActor.run {
                    isBusy = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func sendOTP() {
        isBusy = true
        errorMessage = nil
        infoMessage = nil
        Task {
            do {
                try await authManager.sendVerificationCode(
                    method: loginMethod,
                    rawIdentifier: identifierInput
                )
                await MainActor.run {
                    isBusy = false
                    HapticFeedback.success()
                    infoMessage = loginMethod == .phone ? "6 位验证码已通过短信发送。" : "6 位验证码已通过邮箱发送。"
                    startCountdown()
                }
            } catch {
                await MainActor.run {
                    isBusy = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func submitRegisterAndSetPassword() {
        isBusy = true
        errorMessage = nil
        infoMessage = nil
        Task {
            do {
                try await authManager.verifyOTPAndSetPassword(
                    method: loginMethod,
                    rawIdentifier: identifierInput,
                    code: codeInput,
                    password: passwordInput,
                    confirmPassword: confirmPasswordInput,
                    nickname: nicknameInput
                )
                await MainActor.run {
                    isBusy = false
                    codeInput = ""
                    passwordInput = ""
                    confirmPasswordInput = ""
                    HapticFeedback.success()
                }
            } catch {
                await MainActor.run {
                    isBusy = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func startCountdown() {
        countdownTask?.cancel()
        countdownSeconds = 60
        countdownTask = Task {
            while countdownSeconds > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    countdownSeconds = max(0, countdownSeconds - 1)
                }
            }
        }
    }
}

private struct PersonalPreferenceSettingsView: View {
    @ObservedObject var auth: AuthManager
    @State private var baseline: AccountEditPreferences?
    @State private var draft = PersonalEditPreferences()
    @State private var confirmEnable = false
    @State private var status: String?

    var body: some View {
        Form {
            if let baseline, baseline.enabled {
                Section {
                    preferenceToggle("默认修图引擎", selection: $draft.preferAI, on: "AI 无痕精修", off: "本地极速修图")
                    Picker("首选服务商", selection: Binding(
                        get: { draft.provider },
                        set: {
                            if draft.provider != $0 {
                                draft.provider = $0
                                draft.model = nil
                            }
                        }
                    )) {
                        Text("跟随推荐").tag(nil as AIProviderKind?)
                        ForEach(PersonalEditPreferences.providers) { provider in
                            Text(provider.displayName).tag(Optional(provider))
                        }
                    }
                    HStack {
                        Text("图像模型 ID")
                        Spacer()
                        TextField("留空跟随推荐", text: Binding(
                            get: { draft.model ?? "" },
                            set: { draft.model = $0.isEmpty ? nil : $0 }
                        ))
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    }
                } header: {
                    Text("修图引擎与模型")
                }

                Section {
                    Picker("默认本地字体", selection: $draft.font) {
                        Text("跟随推荐").tag(nil as String?)
                        ForEach(PersonalEditPreferences.fonts, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                    preferenceToggle("自动匹配原字样式", selection: $draft.autoMatchStyle)
                    preferenceToggle("视觉风格诊断", selection: $draft.analyzeStyle)
                } header: {
                    Text("字体与样式匹配")
                }

                Section {
                    Button {
                        var snapshot = draft
                        let model = snapshot.model?.trimmingCharacters(in: .whitespacesAndNewlines)
                        snapshot.model = model?.isEmpty == true ? nil : model
                        synchronize(save: snapshot)
                    } label: {
                        HStack {
                            Spacer()
                            Text("保存到云端账号")
                                .fontWeight(.semibold)
                            Spacer()
                        }
                    }
                    .disabled(draft == baseline.snapshot)

                    Button("从云端重新拉取") { synchronize() }

                    Button("在账号上关闭同步", role: .destructive) { synchronize(enabled: false) }
                } footer: {
                    if let status {
                        Text(status)
                    } else {
                        Text("同步范围仅包含上述修图设置，API Key 仍只保存在本机钥匙串中。")
                    }
                }
            } else if baseline != nil {
                Section {
                    Text("开启后，登录同一账号的设备可自动恢复你常用的修图引擎、模型与字体偏好。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button("开启并恢复云端偏好") { confirmEnable = true }
                } footer: {
                    if let status { Text(status) }
                }
            } else {
                Section {
                    Button("检查并同步账号偏好") { synchronize() }
                } footer: {
                    if let status { Text(status) }
                }
            }

            if auth.preferenceSyncBusy {
                Section {
                    HStack {
                        Spacer()
                        ProgressView("正在同步…")
                        Spacer()
                    }
                }
            }
        }
        .navigationTitle("修图偏好与同步")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("开启个人偏好同步？", isPresented: $confirmEnable, titleVisibility: .visible) {
            Button("同意并拉取") { synchronize(enabled: true) }
            Button("暂不开启", role: .cancel) {}
        } message: {
            Text("同意后，登录当前账号的兼容设备可自动恢复偏好。")
        }
        .disabled(auth.preferenceSyncBusy)
        .onAppear {
            restoreDraft()
            if baseline == nil {
                synchronize()
            } else if auth.shouldOfferPreferenceSync() {
                confirmEnable = true
            }
        }
        .onChange(of: auth.accountEditPreferences) { _, account in
            if account?.enabled != true || baseline == nil || draft == baseline?.snapshot {
                restoreDraft()
            }
            if auth.shouldOfferPreferenceSync() { confirmEnable = true }
        }
    }

    private func preferenceToggle(
        _ label: String, selection: Binding<Bool?>, on: String = "开启", off: String = "关闭"
    ) -> some View {
        Picker(label, selection: selection) {
            Text("跟随推荐").tag(nil as Bool?)
            Text(on).tag(Optional(true))
            Text(off).tag(Optional(false))
        }
    }

    private func restoreDraft() {
        baseline = auth.accountEditPreferences
        draft = baseline?.snapshot ?? PersonalEditPreferences()
    }

    private func synchronize(enabled: Bool? = nil, save: PersonalEditPreferences? = nil) {
        let revision = baseline?.revision
        Task {
            do {
                try await auth.syncEditPreferences(enabled: enabled, save: save, revision: revision)
                restoreDraft()
                if save != nil {
                    status = "已保存到账号。"
                } else {
                    status = baseline?.enabled == true ? "已恢复账号偏好。" : "账号偏好同步已关闭。"
                }
            } catch {
                if error is PreferenceSyncError { restoreDraft() }
                status = error.localizedDescription
            }
        }
    }
}

// MARK: - Mood Tag, Song Share & Compact VIP Detail Sheet

private struct UserMoodTag: Codable, Equatable, Identifiable {
    let emoji: String
    let label: String

    var id: String { "\(emoji)-\(label)" }

    static let presets: [UserMoodTag] = [
        UserMoodTag(emoji: "😊", label: "开心"),
        UserMoodTag(emoji: "🎵", label: "听歌中"),
        UserMoodTag(emoji: "☕", label: "摸鱼中"),
        UserMoodTag(emoji: "🔥", label: "搬砖中"),
        UserMoodTag(emoji: "✨", label: "灵感爆发"),
        UserMoodTag(emoji: "🌙", label: "有点emo"),
        UserMoodTag(emoji: "🏖️", label: "度假中"),
        UserMoodTag(emoji: "💪", label: "干劲满满")
    ]
}

private struct SharedSongItem: Codable, Equatable {
    var title: String
    var artist: String
    var link: String
    var note: String
    var previewURL: String? = nil
    var artworkURL: String? = nil

    var validURL: URL? {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            return nil
        }
        return url
    }

    var validPreviewURL: URL? {
        guard let raw = previewURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty, let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            return nil
        }
        return url
    }

    var validArtworkURL: URL? {
        guard let raw = artworkURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty, let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            return nil
        }
        return url
    }

    func shareMessage(mood: UserMoodTag?, nickname: String) -> String {
        var lines: [String] = []
        if let mood {
            lines.append("\(nickname) 此刻心情：\(mood.emoji) \(mood.label)")
        }
        let artistSuffix = artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : " - \(artist)"
        lines.append("🎵 分享一首歌：《\(title)》\(artistSuffix)")
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedNote.isEmpty {
            lines.append("💬 \(trimmedNote)")
        }
        let trimmedLink = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedLink.isEmpty {
            lines.append("🔗 \(trimmedLink)")
        }
        return lines.joined(separator: "\n")
    }
}

private struct MusicTrackResult: Decodable, Identifiable, Equatable {
    let trackId: Int
    let trackName: String
    let artistName: String
    let previewUrl: String?
    let artworkUrl100: String?
    let trackViewUrl: String?

    var id: Int { trackId }
}

private enum InstalledMusicApp: String, CaseIterable, Identifiable {
    case qqMusic = "qqmusic"
    case netease = "orpheus"
    case kugou = "kugouurl"
    case soda = "luna"
    case kuwo = "kuwo"
    case appleMusic = "music"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .qqMusic: return "QQ音乐"
        case .netease: return "网易云音乐"
        case .kugou: return "酷狗音乐"
        case .soda: return "汽水音乐"
        case .kuwo: return "酷我音乐"
        case .appleMusic: return "Apple Music"
        }
    }

    var launchURL: URL? {
        URL(string: "\(rawValue)://")
    }

    @MainActor
    static func detectInstalled() -> [InstalledMusicApp] {
        allCases.filter { app in
            guard let url = app.launchURL else { return false }
            return UIApplication.shared.canOpenURL(url)
        }
    }
}

private enum SharedMusicClipboardParser {
    static func parse(_ raw: String) -> (title: String, artist: String, link: String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var link = ""
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            let range = NSRange(trimmed.startIndex..., in: trimmed)
            if let match = detector.firstMatch(in: trimmed, range: range), let url = match.url {
                link = url.absoluteString
            }
        }
        var title = ""
        var artist = ""
        if let range = trimmed.range(of: #"《([^》]+)》"#, options: .regularExpression) {
            title = String(trimmed[range]).trimmingCharacters(in: CharacterSet(charactersIn: "《》 "))
        } else if let range = trimmed.range(of: #"「([^」]+)」"#, options: .regularExpression) {
            title = String(trimmed[range]).trimmingCharacters(in: CharacterSet(charactersIn: "「」 "))
        }
        // Try to parse "歌名 - 歌手" or "分享歌手的单曲《歌名》"
        if let artistRange = trimmed.range(of: #"分享(.+?)的单曲"#, options: .regularExpression) {
            let matched = String(trimmed[artistRange])
            artist = matched
                .replacingOccurrences(of: "分享", with: "")
                .replacingOccurrences(of: "的单曲", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if title.isEmpty {
            let cleaned = trimmed
                .replacingOccurrences(of: link, with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.contains(" - ") {
                let parts = cleaned.components(separatedBy: " - ")
                title = parts.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if artist.isEmpty, parts.count > 1 {
                    artist = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                }
            } else if !cleaned.isEmpty {
                title = String(cleaned.prefix(36))
            }
        }
        guard !title.isEmpty || !link.isEmpty else { return nil }
        return (title.isEmpty ? "分享的歌曲" : title, artist, link)
    }

    static func resolveLinkMetadata(urlString: String) async -> (title: String, artist: String)? {
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            return nil
        }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return nil
        }

        let rawTitle = extractMetaContent(html: html, property: "og:title")
            ?? extractHTMLTitle(html: html)
        guard let rawTitle, !rawTitle.isEmpty else { return nil }

        // Clean platform suffixes like "- QQ音乐-千万正版音乐海量无损曲库..." or "- 网易云音乐"
        var cleaned = rawTitle
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let suffixes = [
            "-QQ音乐", "- QQ音乐", "_QQ音乐", " - 网易云音乐", "-网易云音乐",
            " - 单曲 - 网易云音乐", " - 酷狗音乐", " - 汽水音乐", " - Apple Music", " on Apple Music"
        ]
        for suffix in suffixes {
            if let range = cleaned.range(of: suffix) {
                cleaned = String(cleaned[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        if let range = cleaned.range(of: #"《([^》]+)》"#, options: .regularExpression) {
            let book = String(cleaned[range]).trimmingCharacters(in: CharacterSet(charactersIn: "《》 "))
            if !book.isEmpty {
                return (book, "")
            }
        }
        if cleaned.contains(" - ") {
            let parts = cleaned.components(separatedBy: " - ").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            if parts.count >= 2, !parts[0].isEmpty {
                return (parts[0], parts[1])
            }
        }
        if cleaned.contains("-") {
            let parts = cleaned.components(separatedBy: "-").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            if parts.count >= 2, !parts[0].isEmpty {
                return (parts[0], parts[1])
            }
        }
        return (cleaned, "")
    }

    private static func extractMetaContent(html: String, property: String) -> String? {
        let pattern = #"<meta[^>]*property=["']"# + property + #"["'][^>]*content=["']([^"']+)["']"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html) else {
            return nil
        }
        return String(html[range])
    }

    private static func extractHTMLTitle(html: String) -> String? {
        let pattern = #"<title[^>]*>([^<]+)</title>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html) else {
            return nil
        }
        return String(html[range])
    }
}

private enum MusicSearchService {
    private struct SearchResponse: Decodable {
        let results: [MusicTrackResult]
    }

    static func search(term: String) async throws -> [MusicTrackResult] {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var components = URLComponents(string: "https://itunes.apple.com/search")
        components?.queryItems = [
            URLQueryItem(name: "term", value: trimmed),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "country", value: "cn"),
            URLQueryItem(name: "lang", value: "zh_cn"),
            URLQueryItem(name: "limit", value: "12")
        ]
        guard let url = components?.url else { return [] }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.httpMethod = "GET"
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            return []
        }
        let decoded = try JSONDecoder().decode(SearchResponse.self, from: data)
        return decoded.results.filter { $0.previewUrl != nil }
    }
}

@MainActor
private final class InlineMusicPlayer: ObservableObject {
    static let shared = InlineMusicPlayer()

    @Published private(set) var currentURL: URL?
    @Published private(set) var currentTitle: String?
    @Published private(set) var isPlaying: Bool = false

    private var player: AVPlayer?
    private var endObserver: NSObjectProtocol?

    private init() {}

    func toggle(url: URL, title: String) {
        if currentURL == url, let player {
            if isPlaying {
                player.pause()
                isPlaying = false
            } else {
                try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
                try? AVAudioSession.sharedInstance().setActive(true)
                player.play()
                isPlaying = true
            }
            return
        }

        stop()
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)
        let item = AVPlayerItem(url: url)
        let avPlayer = AVPlayer(playerItem: item)
        self.player = avPlayer
        self.currentURL = url
        self.currentTitle = title
        self.isPlaying = true
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isPlaying = false
                self?.player?.seek(to: .zero)
            }
        }
        avPlayer.play()
    }

    func stop() {
        player?.pause()
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        player = nil
        currentURL = nil
        currentTitle = nil
        isPlaying = false
    }
}

private enum ProfileSocialStore {
    private static func moodKey(for userID: String) -> String { "snapocr.profile.mood.\(userID.lowercased())" }
    private static func songKey(for userID: String) -> String { "snapocr.profile.song.\(userID.lowercased())" }

    static func loadMood(for userID: String) -> UserMoodTag? {
        guard let data = UserDefaults.standard.data(forKey: moodKey(for: userID)) else { return nil }
        return try? JSONDecoder().decode(UserMoodTag.self, from: data)
    }

    static func saveMood(_ mood: UserMoodTag?, for userID: String) {
        let key = moodKey(for: userID)
        guard let mood, let data = try? JSONEncoder().encode(mood) else {
            UserDefaults.standard.removeObject(forKey: key)
            return
        }
        UserDefaults.standard.set(data, forKey: key)
    }

    static func loadSong(for userID: String) -> SharedSongItem? {
        guard let data = UserDefaults.standard.data(forKey: songKey(for: userID)) else { return nil }
        return try? JSONDecoder().decode(SharedSongItem.self, from: data)
    }

    static func saveSong(_ song: SharedSongItem?, for userID: String) {
        let key = songKey(for: userID)
        guard let song, let data = try? JSONEncoder().encode(song) else {
            UserDefaults.standard.removeObject(forKey: key)
            return
        }
        UserDefaults.standard.set(data, forKey: key)
    }
}

private struct VIPMembershipDetailSheet: View {
    let currentTier: MembershipTier
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Image(systemName: "crown.fill")
                                .font(.title2)
                                .foregroundStyle(Color(red: 1.0, green: 0.86, blue: 0.40))
                            Text("SnapOCR VIP 会员权益")
                                .font(.title3.bold())
                                .foregroundStyle(Color.white)
                        }
                        Text("当前等级：\(currentTier.rawValue) · 离线识字与自带 Key 永久免费")
                            .font(.caption)
                            .foregroundStyle(Color.white.opacity(0.8))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(18)
                    .background(
                        LinearGradient(
                            colors: [Color(red: 0.12, green: 0.11, blue: 0.16), Color(red: 0.24, green: 0.19, blue: 0.10)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                    )

                    ForEach(MembershipTier.allCases) { tier in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(tier.rawValue)
                                    .font(.headline)
                                Spacer()
                                Text(tier.badgeText)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 3)
                                    .foregroundStyle(tier == .free ? Color.green : Color.orange)
                                    .background((tier == .free ? Color.green : Color.orange).opacity(0.12), in: Capsule())
                            }
                            Text(tier.perkDescription)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .padding(15)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color(.systemGroupedBackground))
            .navigationTitle("VIP 会员介绍")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}


private struct UserProfileDetailView: View {
    @ObservedObject var authManager: AuthManager
    let onEditNickname: () -> Void

    @ObservedObject private var evalService = EvalSampleService.shared
    @ObservedObject private var policyStore = AgentPolicyStore.shared
    @State private var copiedID = false

    private var appVersionText: String {
        let ver = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.5.0"
        let build = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "20"
        return "\(ver) (\(build))"
    }

    var body: some View {
        List {
            if let user = authManager.currentUser {
                Section("基本信息") {
                    HStack(spacing: 14) {
                        Group {
                            if let avatar = authManager.avatarImage {
                                Image(uiImage: avatar)
                                    .resizable()
                                    .scaledToFill()
                            } else {
                                Image("BrandLogo")
                                    .resizable()
                                    .scaledToFit()
                            }
                        }
                        .frame(width: 56, height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                        VStack(alignment: .leading, spacing: 4) {
                            Text(user.nickname)
                                .font(.headline)
                            Text(user.tier.rawValue)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("修改昵称") {
                            onEditNickname()
                        }
                        .font(.caption)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 4)

                    LabeledContent("绑定手机号") {
                        Text(user.phone?.isEmpty == false ? user.phone! : "未绑定")
                            .foregroundStyle(user.phone?.isEmpty == false ? Color.primary : Color.secondary)
                    }

                    LabeledContent("绑定邮箱") {
                        Text(user.email?.isEmpty == false ? user.email! : "未绑定")
                            .foregroundStyle(user.email?.isEmpty == false ? Color.primary : Color.secondary)
                    }

                    LabeledContent("认证状态") {
                        Text(user.isCloudVerified ? "云端安全认证" : "本地账号")
                            .foregroundStyle(user.isCloudVerified ? Color.green : Color.secondary)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("账号 ID")
                            Spacer()
                            Button(copiedID ? "已复制" : "复制 ID") {
                                UIPasteboard.general.string = user.id
                                copiedID = true
                                HapticFeedback.light()
                            }
                            .font(.caption)
                        }
                        Text(user.id)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }

                Section("评测与策略") {
                    LabeledContent("受邀评测资格") {
                        Text(evalService.inviteStatus.invited ? "已受邀（本月 \(evalService.inviteStatus.usedThisMonth)/\(evalService.inviteStatus.quotaPerMonth)）" : "未开通")
                            .foregroundStyle(evalService.inviteStatus.invited ? Color.teal : Color.secondary)
                    }

                    LabeledContent("编排策略版本") {
                        Text(policyStore.activeVersionLabel)
                            .foregroundStyle(.secondary)
                    }

                    LabeledContent("客户端版本") {
                        Text(appVersionText)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("当前未登录账号。")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("个人资料")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await evalService.refreshInviteStatus()
            await policyStore.refreshIfNeeded(force: true)
        }
    }
}

private struct OfflineEngineSettingsView: View {
    @ObservedObject private var engine = OfflineNeuralEngine.shared

    var body: some View {
        Form {
            Section {
                Toggle("启用高级离线消除（LaMa-Dilated）", isOn: $engine.isEnabled)
                LabeledContent("当前引擎状态") {
                    Text(engine.isModelInstalled ? "已安装（ANE 加速）" : "未下载（自动使用 PatchMatch）")
                        .foregroundStyle(engine.isModelInstalled ? Color.green : Color.secondary)
                }
                LabeledContent("本地缓存占用") {
                    Text(String(format: "%.1f MB", engine.cacheSizeMB))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("端侧神经网络消除引擎")
            } footer: {
                Text("主安装包零膨胀。下载后自动做 64 位 SHA-256 完整性校验，大面积或复杂底纹消除将由策略自动路由至 LaMa，小面积继续使用极速 PatchMatch。")
            }

            Section("模型下载与空间管理") {
                if engine.isDownloading {
                    VStack(alignment: .leading, spacing: 8) {
                        ProgressView(value: engine.downloadProgress)
                        HStack {
                            Text(engine.statusMessage ?? "正在下载并校验…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("取消", role: .destructive) {
                                engine.cancelDownload()
                            }
                            .font(.caption)
                        }
                    }
                } else {
                    Button {
                        engine.startDownloadLamaModel()
                    } label: {
                        Label(engine.isModelInstalled ? "重新检查/更新 LaMa 离线引擎" : "按需下载 LaMa 离线引擎（约 30 MB）",
                              systemImage: "arrow.down.circle")
                    }
                    .disabled(engine.isCheckingManifest)
                }

                if engine.cacheSizeMB > 0.05 || engine.isModelInstalled || !engine.installedFontIDs.isEmpty {
                    Button(role: .destructive) {
                        engine.clearCache()
                    } label: {
                        Label("清理离线引擎与字体缓存", systemImage: "trash")
                    }
                    .disabled(engine.isDownloading)
                }

                if let msg = engine.statusMessage, !engine.isDownloading {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                ForEach(engine.availableFontPacks) { spec in
                    let installed = engine.installedFontIDs.contains(spec.id)
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(spec.displayName)
                                .font(.subheadline)
                            Text(String(format: "约 %.1f MB · SHA-256 校验", spec.approxSizeMB))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if installed {
                            Text("已安装")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.green)
                        } else {
                            Button("下载") {
                                engine.startDownloadFontPack(spec)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(engine.isDownloading)
                        }
                    }
                }
            } header: {
                Text("高频印刷体 3500 字子集字体包")
            } footer: {
                Text("按需下载轻量离线字体，提升无网络环境下本地原位改字的字形还原度。")
            }
        }
        .navigationTitle("离线引擎与字体包")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            engine.refreshInstalledState()
            if engine.manifest == nil {
                await engine.fetchManifest()
            }
        }
    }
}
