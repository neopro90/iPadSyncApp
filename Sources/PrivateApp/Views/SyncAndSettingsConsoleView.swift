import SwiftUI
import UIKit

struct PasscodeTierSheetItem: Identifiable {
    let id = UUID()
    let tier: PasscodeTier
}

enum SettingsConsoleSection: String, CaseIterable, Identifiable {
    case syncSources = "Đồng bộ"
    case securityAndSettings = "Cài đặt"
    case logs = "Nhật ký"

    var id: String { rawValue }
}

struct SyncAndSettingsConsoleView: View {
    @EnvironmentObject private var syncStore: SyncStore
    @EnvironmentObject private var lockManager: PasscodeLockManager
    @Environment(\.presentationMode) private var presentationMode

    /// Strict per-tab isolation: `.publicFolder` when opened from Tab "Thư viện", `.privateVault` when opened from Tab "Riêng tư".
    let scopeMode: SyncPrivacyMode

    @State private var selectedSection: SettingsConsoleSection = .syncSources
    @State private var showAddPairSheet: Bool = false

    private var requiredPasscodeTier: PasscodeTier {
        scopeMode == .privateVault ? .privateLibrary : .appEntry
    }

    /// True whenever the user has already unlocked the active tab's corresponding Passcode tier:
    /// - Tab "Thư viện" (`.publicFolder`): App Passcode is set and app is unlocked (`!lockManager.isLocked`)
    /// - Tab "Riêng tư" (`.privateVault`): Private Passcode is set and private library is unlocked (`lockManager.isPrivateLibraryUnlocked`)
    private var isScopeAlreadyUnlocked: Bool {
        switch scopeMode {
        case .publicFolder:
            return lockManager.isPasscodeSet && !lockManager.isLocked
        case .privateVault:
            return lockManager.isPrivatePasscodeSet && lockManager.isPrivateLibraryUnlocked
        }
    }

    var body: some View {
        Group {
            if !isScopeAlreadyUnlocked {
                SettingsPasscodeVerificationGateView(
                    requiredTier: requiredPasscodeTier,
                    onAuthenticated: {},
                    onCancel: {
                        presentationMode.wrappedValue.dismiss()
                    }
                )
            } else {
                let scopedEnabledPairs = syncStore.syncPairs.filter {
                    $0.isEnabled && $0.privacyMode == scopeMode
                }
                let scopedLogs = syncStore.syncLogs.filter {
                    scopeMode == .privateVault ? syncStore.isPrivateLog($0) : !syncStore.isPrivateLog($0)
                }

                NavigationView {
                    Group {
                        switch selectedSection {
                        case .syncSources:
                            SyncPairsView(
                                scopeMode: scopeMode,
                                onRequestAddPair: {
                                    showAddPairSheet = true
                                }
                            )
                        case .securityAndSettings:
                            UnifiedSettingsView(
                                scopeMode: scopeMode,
                                onClose: {
                                    presentationMode.wrappedValue.dismiss()
                                },
                                onRequestAddPair: {
                                    showAddPairSheet = true
                                }
                            )
                        case .logs:
                            SyncLogsView(scopeMode: scopeMode)
                        }
                    }
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarLeading) {
                            Button("Đóng") {
                                presentationMode.wrappedValue.dismiss()
                            }
                        }

                        ToolbarItem(placement: .principal) {
                            Picker("Mục cài đặt", selection: $selectedSection) {
                                ForEach(SettingsConsoleSection.allCases) { sec in
                                    Text(sec.rawValue).tag(sec)
                                }
                            }
                            .pickerStyle(SegmentedPickerStyle())
                            .frame(width: 265)
                        }

                        ToolbarItem(placement: .navigationBarTrailing) {
                            HStack(spacing: 14) {
                                if selectedSection == .syncSources {
                                    Button {
                                        syncStore.syncEnabled(for: scopeMode)
                                    } label: {
                                        Image(systemName: "arrow.triangle.2.circlepath")
                                            .font(.body)
                                    }
                                    .disabled(syncStore.isSyncing(for: scopeMode) || scopedEnabledPairs.isEmpty)
                                } else if selectedSection == .logs && !scopedLogs.isEmpty {
                                    Button(role: .destructive) {
                                        syncStore.clearLogs(for: scopeMode)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.body)
                                            .foregroundColor(.red)
                                    }
                                }

                                Button {
                                    showAddPairSheet = true
                                } label: {
                                    Image(systemName: "plus")
                                        .font(.body.weight(.semibold))
                                }
                                .disabled(syncStore.isSyncing(for: scopeMode))
                            }
                        }
                    }
                    .sheet(isPresented: $showAddPairSheet) {
                        AddEditSyncPairView(existingPair: nil, scopeMode: scopeMode)
                            .environmentObject(syncStore)
                            .environmentObject(GoogleOAuthService.shared)
                            .environmentObject(lockManager)
                    }
                }
                .navigationViewStyle(StackNavigationViewStyle())
            }
        }
    }
}

struct SettingsPasscodeVerificationGateView: View {
    @EnvironmentObject private var lockManager: PasscodeLockManager

    let requiredTier: PasscodeTier
    let onAuthenticated: () -> Void
    let onCancel: () -> Void

    @State private var enteredPin: String = ""
    @State private var errorHint: String? = nil
    @State private var shakeOffset: CGFloat = 0

    private var targetPinLength: Int {
        requiredTier == .privateLibrary ? lockManager.privatePinLength : lockManager.pinLength
    }

    var body: some View {
        NavigationView {
            ZStack {
                Color(red: 0.08, green: 0.09, blue: 0.13)
                    .ignoresSafeArea()

                VStack(spacing: 22) {
                    Spacer()

                    Image(systemName: "lock.fill")
                        .font(.system(size: 34))
                        .foregroundColor(.white)

                    Text("Nhập Passcode")
                        .font(.title3.weight(.medium))
                        .foregroundColor(.white)

                    HStack(spacing: 16) {
                        ForEach(0..<targetPinLength, id: \.self) { idx in
                            Circle()
                                .fill(idx < enteredPin.count ? Color.white : Color.white.opacity(0.2))
                                .frame(width: 15, height: 15)
                                .overlay(Circle().stroke(Color.white.opacity(0.55), lineWidth: 1))
                        }
                    }
                    .offset(x: shakeOffset)
                    .padding(.vertical, 6)

                    if let err = errorHint {
                        Text(err)
                            .font(.footnote)
                            .foregroundColor(Color(red: 1.0, green: 0.48, blue: 0.48))
                    } else {
                        Text(" ")
                            .font(.footnote)
                    }

                    VStack(spacing: 14) {
                        ForEach([[1, 2, 3], [4, 5, 6], [7, 8, 9]], id: \.self) { row in
                            HStack(spacing: 24) {
                                ForEach(row, id: \.self) { num in
                                    Button {
                                        appendDigit("\(num)")
                                    } label: {
                                        Text("\(num)")
                                            .font(.system(size: 26, weight: .medium, design: .rounded))
                                            .foregroundColor(.white)
                                            .frame(width: 70, height: 70)
                                            .background(Color.white.opacity(0.14))
                                            .clipShape(Circle())
                                    }
                                }
                            }
                        }

                        HStack(spacing: 24) {
                            Color.clear.frame(width: 70, height: 70)

                            Button {
                                appendDigit("0")
                            } label: {
                                Text("0")
                                    .font(.system(size: 26, weight: .medium, design: .rounded))
                                    .foregroundColor(.white)
                                    .frame(width: 70, height: 70)
                                    .background(Color.white.opacity(0.14))
                                    .clipShape(Circle())
                            }

                            Button {
                                if !enteredPin.isEmpty {
                                    enteredPin.removeLast()
                                }
                            } label: {
                                Image(systemName: "delete.left.fill")
                                    .font(.title3)
                                    .foregroundColor(.white)
                                    .frame(width: 70, height: 70)
                            }
                        }
                    }

                    Spacer()
                }
                .padding()
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") {
                        onCancel()
                    }
                    .foregroundColor(.white)
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private func appendDigit(_ d: String) {
        guard enteredPin.count < targetPinLength else { return }
        errorHint = nil
        enteredPin.append(d)

        guard enteredPin.count == targetPinLength else { return }
        let candidate = enteredPin
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
            verifyCompletePin(candidate)
        }
    }

    private func verifyCompletePin(_ candidate: String) {
        let unlocked: Bool
        switch requiredTier {
        case .appEntry:
            unlocked = lockManager.verifyAndUnlockApp(pin: candidate)
        case .privateLibrary:
            unlocked = lockManager.verifyAndUnlockPrivateLibrary(pin: candidate)
        }

        if unlocked {
            onAuthenticated()
        } else {
            enteredPin = ""
            if !lockManager.isPasscodeSet {
                onCancel()
                return
            }
            errorHint = "Passcode không đúng"
            triggerShake()
        }
    }

    private func triggerShake() {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        withAnimation(.default) { shakeOffset = -14 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.07) {
            withAnimation(.default) { shakeOffset = 14 }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
            withAnimation(.default) { shakeOffset = 0 }
        }
    }
}

struct UnifiedSettingsView: View {
    @EnvironmentObject private var syncStore: SyncStore
    @EnvironmentObject private var quotaManager: StorageQuotaManager
    @EnvironmentObject private var googleAuth: GoogleOAuthService
    @EnvironmentObject private var lockManager: PasscodeLockManager

    let scopeMode: SyncPrivacyMode
    var onClose: (() -> Void)? = nil
    var onRequestAddPair: (() -> Void)? = nil

    @State private var changePinTierSheet: PasscodeTierSheetItem? = nil
    @State private var manualAccessToken: String = ""
    @State private var manualRefreshToken: String = ""
    @State private var showManualTokenSection: Bool = false
    @State private var alertMessage: String? = nil
    @State private var showAlert: Bool = false

    private var isPrivateScope: Bool {
        scopeMode == .privateVault
    }

    var body: some View {
        Form {
            if let onRequestAddPair = onRequestAddPair {
                Section(header: Text(isPrivateScope ? "Thư mục đồng bộ Tab Riêng tư (Mã hoá)" : "Thư mục đồng bộ Tab Thư viện (Công khai)")) {
                    Button {
                        onRequestAddPair()
                    } label: {
                        Label(
                            isPrivateScope
                                ? "Thêm thư mục Riêng tư (SMB / Google Drive)..."
                                : "Thêm thư mục Công khai (SMB / Google Drive)...",
                            systemImage: "plus.circle.fill"
                        )
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(isPrivateScope ? .purple : .accentColor)
                    }
                    .disabled(syncStore.isSyncing(for: scopeMode))
                }
            }

            Section(
                header: Text(isPrivateScope ? "Bảo mật Tab Riêng tư (Passcode độc lập)" : "Bảo mật Tab Thư viện (Passcode mở App)"),
                footer: Text(
                    isPrivateScope
                    ? "Passcode của Tab Riêng tư hoàn toàn độc lập với Passcode mở ứng dụng và dùng để bảo vệ kho ảnh/video mã hoá AES-256-GCM."
                    : "Passcode này dùng để mở ứng dụng và quản lý riêng các thư mục thuộc Tab Thư viện (Công khai)."
                )
            ) {
                if isPrivateScope {
                    Button {
                        changePinTierSheet = PasscodeTierSheetItem(tier: .privateLibrary)
                    } label: {
                        HStack {
                            Label(
                                "Đổi Passcode Tab Riêng tư (\(lockManager.privatePinLength) số)",
                                systemImage: "lock.shield.fill"
                            )
                            Spacer()
                            Text("AES-256")
                                .font(.caption)
                                .foregroundColor(.purple)
                        }
                    }

                    Toggle("Tự khoá lại Tab Riêng tư khi chuyển về Tab Thư viện", isOn: $lockManager.autoLockPrivateOnTabSwitch)

                    Button {
                        onClose?()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            lockManager.lockPrivateLibrary()
                        }
                    } label: {
                        Label("Khoá Tab Riêng tư ngay bây giờ", systemImage: "lock.fill")
                    }
                } else {
                    Button {
                        changePinTierSheet = PasscodeTierSheetItem(tier: .appEntry)
                    } label: {
                        HStack {
                            Label("Đổi Passcode Tab Thư viện (\(lockManager.pinLength) số)", systemImage: "key.fill")
                            Spacer()
                            Text("Đã bật")
                                .font(.caption)
                                .foregroundColor(.green)
                        }
                    }

                    Toggle("Cho phép dùng \(lockManager.biometricTypeDescription) khi mở App", isOn: $lockManager.biometricsEnabled)

                    Button {
                        onClose?()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            lockManager.lockImmediately()
                        }
                    } label: {
                        Label("Khoá toàn bộ ứng dụng ngay bây giờ", systemImage: "lock.fill")
                    }
                }
            }

            Section(
                header: Text("Cơ chế Khẩn cấp (Nhấn Tab & Nhập sai Passcode)"),
                footer: Text("• Bộ đếm số lần nhập sai Passcode tự động reset về 0 sau 7 ngày.\n• Nếu chọn 'Mã hoá và ẩn', dữ liệu và đường dẫn của tab sẽ biến mất khỏi ứng dụng; gõ đúng Password mã hoá riêng của thư mục vào ô Tìm kiếm ở đúng tab đó để khôi phục.")
            ) {
                Stepper(
                    "Nhấn liên tiếp vào Tab: \(lockManager.tabEmergencyTapLimit) lần",
                    value: $lockManager.tabEmergencyTapLimit,
                    in: 2...5
                )

                Picker("Khi nhấn đủ vào Tab", selection: $lockManager.tabEmergencyAction) {
                    ForEach(EmergencySecurityAction.allCases) { act in
                        Text(act.displayName).tag(act)
                    }
                }

                Stepper(
                    "Giới hạn sai Passcode: \(lockManager.maxFailedPasscodeLimit) lần",
                    value: $lockManager.maxFailedPasscodeLimit,
                    in: 3...10
                )

                Picker("Khi nhập sai quá giới hạn", selection: $lockManager.failedPasscodeAction) {
                    ForEach(EmergencySecurityAction.allCases) { act in
                        Text(act.displayName).tag(act)
                    }
                }
            }

            UpdateCheckSectionView()

            Section(
                header: Text("Tài khoản Google Drive (OAuth 2.0)"),
                footer: Text("Nhập Google OAuth Client ID (loại iOS) hoặc mở mục Nâng cao bên dưới để dán Client Secret + Refresh Token có sẵn từ Router R3P.")
            ) {
                HStack {
                    Image(systemName: googleAuth.isSignedIn ? "checkmark.circle.fill" : "person.crop.circle.badge.exclamationmark")
                        .foregroundColor(googleAuth.isSignedIn ? .green : .orange)
                    Text(googleAuth.isSignedIn ? googleAuth.signedInEmail : "Chưa kết nối tài khoản Google")
                        .fontWeight(.medium)
                }

                TextField("Google OAuth Client ID (...apps.googleusercontent.com)", text: $googleAuth.clientId)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                    .font(.footnote)

                if googleAuth.isSignedIn {
                    Button("Đăng xuất Google Drive", role: .destructive) {
                        googleAuth.signOut()
                    }
                } else {
                    Button {
                        Task {
                            do {
                                try await googleAuth.signInInteractive()
                            } catch {
                                alertMessage = error.localizedDescription
                                showAlert = true
                            }
                        }
                    } label: {
                        HStack {
                            Image(systemName: "person.badge.key.fill")
                            Text("Đăng nhập với Google (OAuth PKCE)")
                        }
                    }
                    .disabled(googleAuth.isAuthenticating)
                }

                DisclosureGroup("Nhập Token thủ công / Desktop Client (Nâng cao)", isExpanded: $showManualTokenSection) {
                    SecureField("Client Secret (cho Desktop/Web Client)", text: $googleAuth.clientSecret)
                        .font(.footnote)
                    TextField("Refresh Token (tuỳ chọn)", text: $manualRefreshToken)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                        .font(.footnote)
                    TextField("Access Token tạm thời (tuỳ chọn)", text: $manualAccessToken)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                        .font(.footnote)
                    Button("Lưu Token thủ công") {
                        Task {
                            do {
                                try await googleAuth.importManualTokens(
                                    accessToken: manualAccessToken,
                                    refreshToken: manualRefreshToken
                                )
                                manualAccessToken = ""
                                manualRefreshToken = ""
                                alertMessage = "Đã lưu và xác thực Token Google Drive thành công!"
                                showAlert = true
                            } catch {
                                alertMessage = error.localizedDescription
                                showAlert = true
                            }
                        }
                    }
                }
            }

            Section(
                header: Text("Bảo vệ bộ nhớ iPad (Chống tràn dung lượng)"),
                footer: Text("Khi dung lượng trống trên iPad giảm xuống chạm mức dự phòng này, quá trình tải thêm tệp mới sẽ tự tạm dừng để máy luôn chạy mượt.")
            ) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Giữ trống tối thiểu:")
                        Spacer()
                        Text("\(String(format: "%.1f", quotaManager.minimumFreeReserveGB)) GB")
                            .fontWeight(.bold)
                            .foregroundColor(.accentColor)
                    }
                    Slider(value: $quotaManager.minimumFreeReserveGB, in: 0.5...8.0, step: 0.5)
                }

                HStack {
                    Text("Dung lượng trống hiện tại")
                    Spacer()
                    Text(StorageQuotaManager.formatBytes(quotaManager.availableBytes))
                        .foregroundColor(.secondary)
                }

                HStack {
                    Text(isPrivateScope ? "Dữ liệu đã lưu (Tab Riêng tư)" : "Dữ liệu đã lưu (Tab Thư viện)")
                    Spacer()
                    Text(StorageQuotaManager.formatBytes(quotaManager.syncedBytes(for: scopeMode)))
                        .foregroundColor(.secondary)
                }
            }

            if !isPrivateScope {
                Section(header: Text("Tự động hoá")) {
                    Toggle("Tự động đồng bộ Tab Thư viện khi mở khoá ứng dụng", isOn: $syncStore.autoSyncOnLaunch)
                }
            }
        }
        .sheet(item: $changePinTierSheet) { item in
            ChangePasscodeSheetView(tier: item.tier)
                .environmentObject(lockManager)
        }
        .alert(isPresented: $showAlert) {
            Alert(
                title: Text("Thông báo"),
                message: Text(alertMessage ?? ""),
                dismissButton: .default(Text("Đóng"))
            )
        }
    }
}
