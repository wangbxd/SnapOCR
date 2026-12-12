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
    @State private var showMoodMusicSheet: Bool = false
    @State private var currentMood: UserMoodTag?
    @State private var sharedSong: SharedSongItem?
    @StateObject private var musicPlayer = InlineMusicPlayer.shared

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
            .sheet(isPresented: $showMoodMusicSheet) {
                MoodAndMusicSheet(
                    nickname: authManager.currentUser?.nickname ?? "SnapOCR 用户",
                    selectedMood: currentMood,
                    selectedSong: sharedSong,
                    player: musicPlayer,
                    onSaveMood: { picked in
                        currentMood = picked
                        if let uid = authManager.currentUser?.id {
                            ProfileSocialStore.saveMood(picked, for: uid)
                        }
                    },
                    onSaveSong: { updated in
                        sharedSong = updated
                        if updated == nil {
                            musicPlayer.stop()
                        }
                        if let uid = authManager.currentUser?.id {
                            ProfileSocialStore.saveSong(updated, for: uid)
                        }
                    }
                )
            }
            .onAppear {
                loadSocialState(for: authManager.currentUser?.id)
            }
            .onChange(of: authManager.currentUser?.id) { _, newID in
                loadSocialState(for: newID)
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
                "注销账号将永久清除当前账户与本地登录凭证，且无法恢复，确认注销？",
                isPresented: $showDeleteConfirm,
                titleVisibility: .visible
            ) {
                Button("确认永久注销账号", role: .destructive) {
                    authManager.deleteAccount()
                    infoMessage = "账号已安全注销"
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
                            showMoodMusicSheet = true
                        } label: {
                            HStack(spacing: 6) {
                                Text(currentMood?.emoji ?? "✨")
                                    .font(.caption)
                                Text(moodAndSongCapsuleTitle)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Color.white)
                                    .lineLimit(1)
                                Image(systemName: "chevron.down")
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

            // Profile & Preference Settings Card
            VStack(spacing: 0) {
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

private struct MoodAndMusicSheet: View {
    let nickname: String
    let selectedMood: UserMoodTag?
    let selectedSong: SharedSongItem?
    @ObservedObject var player: InlineMusicPlayer
    let onSaveMood: (UserMoodTag?) -> Void
    let onSaveSong: (SharedSongItem?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var moodDraft: UserMoodTag?
    @State private var customEmoji: String = "🌟"
    @State private var customLabel: String = ""

    @State private var songDraft: SharedSongItem?
    @State private var searchQuery: String = ""
    @State private var searchResults: [MusicTrackResult] = []
    @State private var isSearching: Bool = false
    @State private var searchError: String?
    @State private var showManualEntry: Bool = false
    @State private var manualTitle: String = ""
    @State private var manualArtist: String = ""
    @State private var manualLink: String = ""
    @State private var noteDraft: String = ""
    @State private var installedApps: [InstalledMusicApp] = []
    @State private var clipboardHint: String?

    private let quickArtists = ["周杰伦", "陈奕迅", "林俊杰", "陶喆", "邓紫棋"]

    init(
        nickname: String,
        selectedMood: UserMoodTag?,
        selectedSong: SharedSongItem?,
        player: InlineMusicPlayer,
        onSaveMood: @escaping (UserMoodTag?) -> Void,
        onSaveSong: @escaping (SharedSongItem?) -> Void
    ) {
        self.nickname = nickname
        self.selectedMood = selectedMood
        self.selectedSong = selectedSong
        self.player = player
        self.onSaveMood = onSaveMood
        self.onSaveSong = onSaveSong
        _moodDraft = State(initialValue: selectedMood)
        _songDraft = State(initialValue: selectedSong)
        _noteDraft = State(initialValue: selectedSong?.note ?? "")
        _manualTitle = State(initialValue: selectedSong?.title ?? "")
        _manualArtist = State(initialValue: selectedSong?.artist ?? "")
        _manualLink = State(initialValue: selectedSong?.link ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("此刻心情") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 8)], spacing: 8) {
                        ForEach(UserMoodTag.presets) { preset in
                            let selected = moodDraft == preset
                            Button {
                                let next: UserMoodTag? = selected ? nil : preset
                                moodDraft = next
                                onSaveMood(next)
                                HapticFeedback.light()
                            } label: {
                                HStack(spacing: 4) {
                                    Text(preset.emoji)
                                    Text(preset.label)
                                        .font(.caption.weight(selected ? .semibold : .regular))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .foregroundStyle(selected ? Color.white : Color.primary)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(selected ? Color.indigo : Color(.tertiarySystemGroupedBackground))
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)

                    HStack(spacing: 8) {
                        TextField("表情", text: $customEmoji)
                            .frame(width: 44)
                            .multilineTextAlignment(.center)
                            .padding(6)
                            .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
                        TextField("自定义心情（如：下班听歌）", text: $customLabel)
                            .submitLabel(.done)
                        Button("选用") {
                            let label = customLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                            let emoji = customEmoji.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !label.isEmpty else { return }
                            let tag = UserMoodTag(emoji: emoji.isEmpty ? "✨" : String(emoji.prefix(2)), label: String(label.prefix(12)))
                            moodDraft = tag
                            onSaveMood(tag)
                            customLabel = ""
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(customLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                if let song = songDraft {
                    Section("当前分享的歌曲") {
                        HStack(spacing: 12) {
                            if let artURL = song.validArtworkURL {
                                AsyncImage(url: artURL) { image in
                                    image.resizable().scaledToFill()
                                } placeholder: {
                                    Color(.tertiarySystemFill)
                                }
                                .frame(width: 48, height: 48)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            } else {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(Color.indigo.opacity(0.16))
                                    Image(systemName: "music.note")
                                        .foregroundStyle(Color.indigo)
                                }
                                .frame(width: 48, height: 48)
                            }

                            VStack(alignment: .leading, spacing: 3) {
                                Text(song.title)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                Text(song.artist.isEmpty ? "单曲循环中" : song.artist)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()

                            if let previewURL = song.validPreviewURL {
                                let isPlayingThis = player.isPlaying && player.currentURL == previewURL
                                Button {
                                    player.toggle(url: previewURL, title: song.title)
                                } label: {
                                    Image(systemName: isPlayingThis ? "pause.circle.fill" : "play.circle.fill")
                                        .font(.title2)
                                        .foregroundStyle(Color.indigo)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        TextField("加一句此刻的听歌心情（选填）", text: $noteDraft)
                            .onChange(of: noteDraft) { _, newValue in
                                var updated = song
                                updated.note = newValue
                                songDraft = updated
                                onSaveSong(updated)
                            }

                        HStack(spacing: 10) {
                            ShareLink(item: song.shareMessage(mood: moodDraft, nickname: nickname)) {
                                Label("分享给好友", systemImage: "square.and.arrow.up")
                                    .font(.caption.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.indigo)

                            if let url = song.validURL {
                                Link(destination: url) {
                                    Label("音乐 App 打开", systemImage: "arrow.up.right.square")
                                        .font(.caption.weight(.semibold))
                                }
                                .buttonStyle(.bordered)
                            }

                            Button(role: .destructive) {
                                songDraft = nil
                                noteDraft = ""
                                onSaveSong(nil)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }

                Section {
                    if !installedApps.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(installedApps) { app in
                                    Button {
                                        if let url = app.launchURL {
                                            UIApplication.shared.open(url)
                                        }
                                    } label: {
                                        Label("打开\(app.displayName)", systemImage: "arrow.up.right.square")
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
                        importFromClipboard()
                    } label: {
                        Label("从剪贴板导入（QQ音乐 / 网易云复制的分享）", systemImage: "doc.on.clipboard")
                            .font(.subheadline.weight(.medium))
                    }

                    if let clipboardHint {
                        Text(clipboardHint)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text(installedApps.isEmpty ? "联动手机音乐软件" : "本机已安装的音乐软件")
                } footer: {
                    Text("在 QQ音乐、网易云等 App 中点「复制链接」后回到这里一键导入，会自动匹配内置试听流以便在 App 内直接播放。")
                }

                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField("搜歌名或歌手（支持在线试听播放）", text: $searchQuery)
                            .submitLabel(.search)
                            .onSubmit { runMusicSearch() }
                        if isSearching {
                            ProgressView().controlSize(.small)
                        } else {
                            Button("搜索") { runMusicSearch() }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(quickArtists, id: \.self) { artist in
                                Button(artist) {
                                    searchQuery = artist
                                    runMusicSearch()
                                }
                                .font(.caption)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color(.tertiarySystemGroupedBackground), in: Capsule())
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if let searchError {
                        Text(searchError)
                            .font(.caption)
                            .foregroundStyle(Color.orange)
                    }

                    ForEach(searchResults) { track in
                        let previewURL = track.previewUrl.flatMap(URL.init(string:))
                        let isPlayingTrack = previewURL != nil && player.isPlaying && player.currentURL == previewURL
                        let isPicked = songDraft?.title == track.trackName && songDraft?.artist == track.artistName
                        HStack(spacing: 10) {
                            if let art = track.artworkUrl100.flatMap(URL.init(string:)) {
                                AsyncImage(url: art) { image in
                                    image.resizable().scaledToFill()
                                } placeholder: {
                                    Color(.tertiarySystemFill)
                                }
                                .frame(width: 42, height: 42)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.trackName)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Text(track.artistName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()

                            if let previewURL {
                                Button {
                                    player.toggle(url: previewURL, title: track.trackName)
                                } label: {
                                    Image(systemName: isPlayingTrack ? "pause.circle.fill" : "play.circle")
                                        .font(.title3)
                                        .foregroundStyle(Color.indigo)
                                }
                                .buttonStyle(.plain)
                            }

                            Button(isPicked ? "已选" : "选用") {
                                let picked = SharedSongItem(
                                    title: track.trackName,
                                    artist: track.artistName,
                                    link: track.trackViewUrl ?? "",
                                    note: noteDraft,
                                    previewURL: track.previewUrl,
                                    artworkURL: track.artworkUrl100
                                )
                                songDraft = picked
                                onSaveSong(picked)
                                HapticFeedback.success()
                            }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.borderedProminent)
                            .tint(isPicked ? Color.green : Color.indigo)
                            .controlSize(.small)
                        }
                    }
                } header: {
                    Text("在线曲库搜歌 & App 内播放（兜底曲库）")
                } footer: {
                    Text("保留 Apple 官方音乐曲库作为通用兜底，支持直接搜歌并在 App 内试听播放，选定后回到「我的」卡片也可一键播放和分享。")
                }

                Section {
                    DisclosureGroup("手动填写歌名或粘贴网易云 / QQ音乐链接", isExpanded: $showManualEntry) {
                        TextField("歌名（如：晴天）", text: $manualTitle)
                        TextField("歌手（如：周杰伦）", text: $manualArtist)
                        TextField("歌曲链接（可选）", text: $manualLink)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("保存手动填写的歌曲") {
                            let title = manualTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !title.isEmpty else { return }
                            let item = SharedSongItem(
                                title: title,
                                artist: manualArtist.trimmingCharacters(in: .whitespacesAndNewlines),
                                link: manualLink.trimmingCharacters(in: .whitespacesAndNewlines),
                                note: noteDraft
                            )
                            songDraft = item
                            onSaveSong(item)
                            showManualEntry = false
                        }
                        .disabled(manualTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .navigationTitle("心情与音乐")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                installedApps = InstalledMusicApp.detectInstalled()
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func importFromClipboard() {
        guard let raw = UIPasteboard.general.string,
              let parsed = SharedMusicClipboardParser.parse(raw) else {
            clipboardHint = "剪贴板里还没有歌曲分享内容，请先去 QQ音乐 / 网易云复制歌曲链接。"
            return
        }
        var item = SharedSongItem(
            title: parsed.title,
            artist: parsed.artist,
            link: parsed.link,
            note: noteDraft
        )
        songDraft = item
        onSaveSong(item)
        clipboardHint = "已导入《\(item.title)》，正在匹配 App 内试听音源…"
        let query = [parsed.title, parsed.artist].filter { !$0.isEmpty }.joined(separator: " ")
        Task {
            if let match = try? await MusicSearchService.search(term: query).first {
                await MainActor.run {
                    item.previewURL = match.previewUrl
                    item.artworkURL = match.artworkUrl100
                    if item.artist.isEmpty { item.artist = match.artistName }
                    songDraft = item
                    onSaveSong(item)
                    clipboardHint = "已导入《\(item.title)》并匹配到内置试听音源，可直接点击播放。"
                }
            } else {
                await MainActor.run {
                    clipboardHint = "已导入《\(item.title)》，可点「音乐 App 打开」跳转原 App 播放。"
                }
            }
        }
    }

    private func runMusicSearch() {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !isSearching else { return }
        isSearching = true
        searchError = nil
        Task {
            defer { Task { @MainActor in isSearching = false } }
            do {
                let items = try await MusicSearchService.search(term: query)
                await MainActor.run {
                    searchResults = items
                    if items.isEmpty {
                        searchError = "未搜到可播放的歌曲，可换个关键词试试。"
                    }
                }
            } catch {
                await MainActor.run {
                    searchError = "搜歌失败：\(error.localizedDescription)"
                }
            }
        }
    }
}
