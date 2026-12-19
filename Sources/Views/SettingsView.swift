import SwiftUI

struct SyncLogsView: View {
    @EnvironmentObject private var syncStore: SyncStore

    var body: some View {
        NavigationView {
            List {
                if syncStore.syncLogs.isEmpty {
                    Text("Chưa có lịch sử phiên đồng bộ nào.")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(syncStore.syncLogs) { run in
                        NavigationLink(destination: SyncRunDetailView(record: run)) {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Image(systemName: run.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                        .foregroundColor(run.succeeded ? .green : .orange)
                                    Text(run.pairTitle)
                                        .font(.headline)
                                    Spacer()
                                    Text(run.provider.shortName)
                                        .font(.caption2)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.accentColor.opacity(0.15))
                                        .cornerRadius(4)
                                }

                                Text(run.summaryMessage)
                                    .font(.subheadline)
                                    .foregroundColor(.primary)

                                Text("\(run.finishedAt.formatted(date: .abbreviated, time: .standard)) • Tải về \(StorageQuotaManager.formatBytes(run.bytesDownloaded)) • Đẩy lên \(StorageQuotaManager.formatBytes(run.bytesUploaded))")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
            .listStyle(InsetGroupedListStyle())
            .navigationTitle("Nhật ký đồng bộ")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if !syncStore.syncLogs.isEmpty {
                        Button("Xoá nhật ký", role: .destructive) {
                            syncStore.clearLogs()
                        }
                    }
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }
}

struct SyncRunDetailView: View {
    let record: SyncRunRecord

    var body: some View {
        List {
            Section(header: Text("Tổng quan")) {
                HStack {
                    Text("Thư mục")
                    Spacer()
                    Text(record.pairTitle).foregroundColor(.secondary)
                }
                HStack {
                    Text("Thời gian")
                    Spacer()
                    Text(record.startedAt.formatted(date: .abbreviated, time: .standard)).foregroundColor(.secondary)
                }
                HStack {
                    Text("Tải về / Đẩy lên / Xoá")
                    Spacer()
                    Text("\(record.downloadedCount) / \(record.uploadedCount) / \(record.deletedCount)").foregroundColor(.secondary)
                }
                HStack {
                    Text("Kết quả")
                    Spacer()
                    Text(record.summaryMessage).foregroundColor(record.succeeded ? .green : .orange)
                }
            }

            Section(header: Text("Chi tiết từng tệp (\(record.events.count))")) {
                if record.events.isEmpty {
                    Text("Không có thay đổi tệp nào trong phiên này.")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(record.events) { ev in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: ev.action.systemIcon)
                                .foregroundColor(ev.action == .error || ev.action == .skippedQuota ? .red : .accentColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ev.relativePath)
                                    .font(.subheadline)
                                HStack {
                                    Text(ev.action.label)
                                        .font(.caption.weight(.semibold))
                                    if ev.bytesTransferred > 0 {
                                        Text("• \(StorageQuotaManager.formatBytes(ev.bytesTransferred))")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                }
                                if let detail = ev.detail {
                                    Text(detail)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .listStyle(InsetGroupedListStyle())
        .navigationTitle("Chi tiết phiên Sync")
    }
}

struct SettingsView: View {
    @EnvironmentObject private var syncStore: SyncStore
    @EnvironmentObject private var quotaManager: StorageQuotaManager
    @EnvironmentObject private var googleAuth: GoogleOAuthService

    @State private var manualAccessToken: String = ""
    @State private var manualRefreshToken: String = ""
    @State private var showManualTokenSection: Bool = false
    @State private var alertMessage: String? = nil
    @State private var showAlert: Bool = false

    var body: some View {
        NavigationView {
            Form {
                Section(
                    header: Text("Tài khoản Google Drive (OAuth 2.0)"),
                    footer: Text("Hướng dẫn tạo Client ID miễn phí: Vào Google Cloud Console -> APIs & Services -> Bật Google Drive API -> Credentials -> Create OAuth client ID -> Chọn loại 'iOS' (Bundle ID nhập bất kỳ như com.r3p.ipadsync) -> Dán Client ID vào ô trên và bấm Đăng nhập.")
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
                        SecureField("Client Secret (chỉ dùng cho Desktop/Web Client)", text: $googleAuth.clientSecret)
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
                    footer: Text("Rất quan trọng cho iPad 32 GB: Khi dung lượng trống trên iPad giảm xuống chạm mức dự phòng này, iPadSync sẽ tự động dừng tải thêm tệp mới để máy luôn hoạt động mượt và không bị treo táo.")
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
                        Text("Dữ liệu iPadSync đang lưu")
                        Spacer()
                        Text(StorageQuotaManager.formatBytes(quotaManager.appSyncedBytes))
                            .foregroundColor(.secondary)
                    }
                }

                Section(header: Text("Tự động hoá")) {
                    Toggle("Tự động đồng bộ tất cả khi mở ứng dụng", isOn: $syncStore.autoSyncOnLaunch)
                }
            }
            .navigationTitle("Cài đặt")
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
