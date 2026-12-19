import SwiftUI
import UIKit

struct PasscodeTierSheetItem: Identifiable {
    let id = UUID()
    let tier: PasscodeTier
}

enum SettingsAccessLevel {
    case locked
    case publicOnly
    case fullPublicAndPrivate
}

struct SyncAndSettingsConsoleView: View {
    @EnvironmentObject private var lockManager: PasscodeLockManager
    @Environment(\.presentationMode) private var presentationMode

    @State private var accessLevel: SettingsAccessLevel = .locked

    var body: some View {
        Group {
            if accessLevel == .locked {
                SettingsPasscodeVerificationGateView(
                    onAuthenticated: { grantedLevel in
                        accessLevel = grantedLevel
                    },
                    onCancel: {
                        presentationMode.wrappedValue.dismiss()
                    }
                )
            } else {
                let canSeePrivate = (accessLevel == .fullPublicAndPrivate)
                TabView {
                    SyncPairsView(
                        allowPrivateAccess: canSeePrivate,
                        onClose: {
                            presentationMode.wrappedValue.dismiss()
                        }
                    )
                    .tabItem {
                        Label("Đồng bộ", systemImage: "arrow.triangle.2.circlepath.circle.fill")
                    }

                    UnifiedSettingsView(
                        allowPrivateAccess: canSeePrivate,
                        onClose: {
                            presentationMode.wrappedValue.dismiss()
                        }
                    )
                    .tabItem {
                        Label("Bảo mật & Update", systemImage: "lock.shield.fill")
                    }

                    LocalFileBrowserView()
                        .tabItem {
                            Label("Tệp Công khai", systemImage: "folder.fill")
                        }

                    SyncLogsView()
                        .tabItem {
                            Label("Nhật ký", systemImage: "clock.arrow.circlepath")
                        }
                }
            }
        }
    }
}

struct SettingsPasscodeVerificationGateView: View {
    @EnvironmentObject private var lockManager: PasscodeLockManager

    let onAuthenticated: (SettingsAccessLevel) -> Void
    let onCancel: () -> Void

    @State private var enteredPin: String = ""
    @State private var errorHint: String? = nil

    private var maxPinLength: Int {
        max(lockManager.pinLength, lockManager.isPrivatePasscodeSet ? lockManager.privatePinLength : lockManager.pinLength)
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
                        ForEach(0..<maxPinLength, id: \.self) { idx in
                            Circle()
                                .fill(idx < enteredPin.count ? Color.white : Color.white.opacity(0.2))
                                .frame(width: 15, height: 15)
                                .overlay(Circle().stroke(Color.white.opacity(0.55), lineWidth: 1))
                        }
                    }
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
        guard enteredPin.count < maxPinLength else { return }
        errorHint = nil
        enteredPin.append(d)

        // Check exact match immediately when length matches Tier-3 or Tier-2
        if lockManager.isPrivatePasscodeSet && enteredPin.count == lockManager.privatePinLength {
            if lockManager.matchesPrivatePasscode(enteredPin) {
                lockManager.markSuccessfulVerification()
                onAuthenticated(.fullPublicAndPrivate)
                return
            }
        }

        if enteredPin.count == lockManager.pinLength {
            if lockManager.matchesAppPasscode(enteredPin) {
                lockManager.markSuccessfulVerification()
                let level: SettingsAccessLevel = lockManager.isPrivatePasscodeSet ? .publicOnly : .fullPublicAndPrivate
                onAuthenticated(level)
                return
            }
        }

        if enteredPin.count == maxPinLength {
            enteredPin = ""
            let wiped = lockManager.recordFailedAttemptAndCheckWipe()
            if wiped {
                onCancel()
                return
            }
            errorHint = "Passcode không đúng"
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }
}

struct UnifiedSettingsView: View {
    @EnvironmentObject private var syncStore: SyncStore
    @EnvironmentObject private var quotaManager: StorageQuotaManager
    @EnvironmentObject private var googleAuth: GoogleOAuthService
    @EnvironmentObject private var lockManager: PasscodeLockManager

    var allowPrivateAccess: Bool = true
    var onClose: (() -> Void)? = nil

    @State private var changePinTierSheet: PasscodeTierSheetItem? = nil
    @State private var manualAccessToken: String = ""
    @State private var manualRefreshToken: String = ""
    @State private var showManualTokenSection: Bool = false
    @State private var alertMessage: String? = nil
    @State private var showAlert: Bool = false

    var body: some View {
        NavigationView {
            Form {
                Section(
                    header: Text("Hệ thống Bảo mật 3 Tầng Passcode"),
                    footer: Text("• Tầng 1: Passcode khoá màn hình iPad.\n• Tầng 2: Passcode mở ứng dụng iPadSync (xem Thư viện Công khai).\n• Tầng 3: Passcode độc lập giải mã AES-256 cho Tab Thư viện Riêng tư.\n• Khẩn cấp: Chạm 3 lần liên tiếp vào tên Tab dưới đáy để xoá tức thì toàn bộ dữ liệu và đường dẫn của Tab đó.")
                ) {
                    Button {
                        changePinTierSheet = PasscodeTierSheetItem(tier: .appEntry)
                    } label: {
                        HStack {
                            Label("Tầng 2: Đổi Passcode mở App (\(lockManager.pinLength) số)", systemImage: "key.fill")
                            Spacer()
                            Text("Đã bật")
                                .font(.caption)
                                .foregroundColor(.green)
                        }
                    }

                    Toggle("Cho phép dùng \(lockManager.biometricTypeDescription) ở Tầng 2", isOn: $lockManager.biometricsEnabled)

                    if allowPrivateAccess || !lockManager.isPrivatePasscodeSet {
                        Button {
                            changePinTierSheet = PasscodeTierSheetItem(tier: .privateLibrary)
                        } label: {
                            HStack {
                                Label(
                                    lockManager.isPrivatePasscodeSet
                                        ? "Tầng 3: Đổi Passcode Thư viện Riêng tư (\(lockManager.privatePinLength) số)"
                                        : "Tầng 3: Thiết lập Passcode Thư viện Riêng tư",
                                    systemImage: "lock.shield.fill"
                                )
                                Spacer()
                                Text(lockManager.isPrivatePasscodeSet ? "Đã mã hoá" : "Chưa đặt")
                                    .font(.caption)
                                    .foregroundColor(lockManager.isPrivatePasscodeSet ? .purple : .orange)
                            }
                        }

                        Toggle("Tự khoá lại Tab Riêng tư ngay khi chuyển về Tab Công khai", isOn: $lockManager.autoLockPrivateOnTabSwitch)
                    }

                    Button {
                        onClose?()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            lockManager.lockImmediately()
                        }
                    } label: {
                        Label("Khoá toàn bộ ứng dụng ngay bây giờ", systemImage: "lock.fill")
                    }
                }

                Section(
                    header: Text("Cơ chế Khẩn cấp (Nhấn Tab & Nhập sai Passcode)"),
                    footer: Text("• Bộ đếm số lần nhập sai Passcode tự động reset về 0 sau 7 ngày.\n• Nếu chọn 'Mã hoá và ẩn', dữ liệu và đường dẫn sẽ biến mất khỏi ứng dụng; gõ đúng Password mã hoá riêng của thư mục vào ô Tìm kiếm ở tab tương ứng ('Thư viện' hoặc 'Riêng tư') để khôi phục.")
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
                        Text("Tổng dữ liệu đã đồng bộ")
                        Spacer()
                        Text(StorageQuotaManager.formatBytes(quotaManager.appSyncedBytes))
                            .foregroundColor(.secondary)
                    }
                }

                Section(header: Text("Tự động hoá")) {
                    Toggle("Tự động đồng bộ ngầm khi mở khoá ứng dụng", isOn: $syncStore.autoSyncOnLaunch)
                }
            }
            .navigationTitle("Bảo mật, Update & Cài đặt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if let onClose = onClose {
                        Button("Đóng") {
                            onClose()
                        }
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
        .navigationViewStyle(StackNavigationViewStyle())
    }
}
