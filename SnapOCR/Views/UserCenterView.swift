import SwiftUI

struct UserCenterView: View {
    @ObservedObject var authManager: AuthManager
    var embeddedInTab: Bool = false
    @Environment(\.dismiss) private var dismiss

    @State private var loginMethod: AuthLoginMethod = .email
    @State private var identifierInput: String = ""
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
    @State private var showDeleteConfirm: Bool = false
    @State private var showLogoutConfirm: Bool = false

    var body: some View {
        NavigationStack {
            Group {
                if let user = authManager.currentUser {
                    loggedInView(user: user)
                } else {
                    loginRegisterView
                }
            }
            .navigationTitle(authManager.isLoggedIn ? "个人中心" : "登录 / 注册")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !embeddedInTab {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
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
                    authManager.updateNickname(editNicknameDraft)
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

    // MARK: - Login / Register View (Clean Customer-Facing UI)

    private var loginRegisterView: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("欢迎使用 SnapOCR")
                        .font(.headline)
                    Text("支持邮箱与手机号 6 位验证码快捷登录/注册，未注册账号验证通过后自动创建。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)

                Picker("验证方式", selection: $loginMethod) {
                    Text("邮箱（推荐）").tag(AuthLoginMethod.email)
                    Text("手机号").tag(AuthLoginMethod.phone)
                }
                .pickerStyle(.segmented)
                .onChange(of: loginMethod) { _ in
                    identifierInput = ""
                    codeInput = ""
                }

                if loginMethod == .phone {
                    Text("注：国内手机短信通道正在企业资质审核中，推荐优先使用「邮箱」获取 6 位验证码。")
                        .font(.caption2)
                        .foregroundStyle(Color.orange)
                }

                TextField(loginMethod.placeholder, text: $identifierInput)
                    .keyboardType(loginMethod == .phone ? .phonePad : .emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                HStack {
                    TextField("6 位验证码", text: $codeInput)
                        .keyboardType(.numberPad)
                        .textInputAutocapitalization(.never)

                    Button {
                        sendOTP()
                    } label: {
                        Text(countdownSeconds > 0 ? "\(countdownSeconds)s 后重发" : "获取验证码")
                            .font(.subheadline)
                            .fontWeight(.medium)
                    }
                    .buttonStyle(.bordered)
                    .disabled(isBusy || countdownSeconds > 0 || identifierInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                TextField("昵称（选填，首次注册生效）", text: $nicknameInput)

                if let hint = authManager.lastDemoCodeHint {
                    Text(hint)
                        .font(.caption)
                        .foregroundStyle(Color.blue)
                }

                Toggle(isOn: $agreedToTerms) {
                    Text("我已阅读并同意《用户协议》与《隐私政策》")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Button {
                    submitVerifyAndLogin()
                } label: {
                    HStack {
                        Spacer()
                        if isBusy {
                            ProgressView()
                        } else {
                            Text("验证并登录 / 注册")
                                .fontWeight(.semibold)
                        }
                        Spacer()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isBusy || !agreedToTerms || codeInput.trimmingCharacters(in: .whitespacesAndNewlines).count != 6)
            }

            if let info = infoMessage {
                Section {
                    Text(info)
                        .font(.caption)
                        .foregroundStyle(Color.green)
                }
            }
        }
    }

    // MARK: - Logged-In Account & Membership View

    private func loggedInView(user: UserProfile) -> some View {
        Form {
            Section("账号信息") {
                HStack(spacing: 14) {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.system(size: 46))
                        .foregroundStyle(Color.accentColor)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(user.nickname)
                                .font(.headline)
                            Text(user.tier.rawValue)
                                .font(.caption2)
                                .fontWeight(.semibold)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .foregroundStyle(Color.blue)
                                .background(Color.blue.opacity(0.12), in: Capsule())
                        }
                        Text(user.displayAccount)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("云端账号已安全认证")
                            .font(.caption2)
                            .foregroundStyle(Color.green)
                    }
                }
                .padding(.vertical, 4)

                Button("修改昵称") {
                    editNicknameDraft = user.nickname
                    showEditNicknameAlert = true
                }
            }

            Section("会员权益") {
                ForEach(MembershipTier.allCases) { tier in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(tier.rawValue)
                                .font(.subheadline)
                                .fontWeight(.semibold)
                            Spacer()
                            Text(tier.badgeText)
                                .font(.caption)
                                .foregroundStyle(tier == .free ? Color.green : Color.orange)
                        }
                        Text(tier.perkDescription)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }

            Section("账号安全与管理") {
                Button("退出登录") {
                    showLogoutConfirm = true
                }

                Button("注销账号（永久删除账户数据）", role: .destructive) {
                    showDeleteConfirm = true
                }
            }
        }
    }

    // MARK: - Actions

    private func sendOTP() {
        isBusy = true
        errorMessage = nil
        infoMessage = nil
        Task {
            do {
                let demoCode = try await authManager.sendVerificationCode(
                    method: loginMethod,
                    rawIdentifier: identifierInput
                )
                await MainActor.run {
                    isBusy = false
                    if !demoCode.isEmpty {
                        codeInput = demoCode
                    }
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

    private func submitVerifyAndLogin() {
        isBusy = true
        errorMessage = nil
        infoMessage = nil
        Task {
            do {
                try await authManager.verifyAndSignIn(
                    method: loginMethod,
                    rawIdentifier: identifierInput,
                    code: codeInput,
                    nickname: nicknameInput
                )
                await MainActor.run {
                    isBusy = false
                    codeInput = ""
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
