import SwiftUI

struct PasscodeTierSheetItem: Identifiable {
    let id = UUID()
    let tier: PasscodeTier
}

struct SyncAndSettingsConsoleView: View {
    @Environment(\.presentationMode) private var presentationMode

    var body: some View {
        TabView {
            SyncPairsView(onClose: {
                presentationMode.wrappedValue.dismiss()
            })
            .tabItem {
                Label("Đồng bộ", systemImage: "arrow.triangle.2.circlepath.circle.fill")
            }

            UnifiedSettingsView(onClose: {
                presentationMode.wrappedValue.dismiss()
            })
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

struct UnifiedSettingsView: View {
    @EnvironmentObject private var syncStore: SyncStore
    @EnvironmentObject private var quotaManager: StorageQuotaManager
    @EnvironmentObject private var googleAuth: GoogleOAuthService
    @EnvironmentObject private var lockManager: PasscodeLockManager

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
                    footer: Text("• Tầng 1: Passcode khoá màn hình iPad.\n• Tầng 2: Passcode mở ứng dụng iPadSync (xem Thư viện Công khai).\n• Tầng 3: Passcode độc lập giải mã AES-256 cho Tab Thư viện Riêng tư (bắt buộc khác Tầng 2).")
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

                    Button {
                        onClose?()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            lockManager.lockImmediately()
                        }
                    } label: {
                        Label("Khoá toàn bộ ứng dụng ngay bây giờ", systemImage: "lock.fill")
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
