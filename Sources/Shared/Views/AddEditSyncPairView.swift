import SwiftUI

struct AddEditSyncPairView: View {
    @EnvironmentObject private var syncStore: SyncStore
    @EnvironmentObject private var googleAuth: GoogleOAuthService
    @EnvironmentObject private var lockManager: PasscodeLockManager
    @Environment(\.presentationMode) private var presentationMode

    let existingPair: SyncPair?
    let scopeMode: SyncPrivacyMode

    @State private var pairId: UUID = UUID()
    @State private var title: String = ""
    @State private var provider: SyncProviderType = .smb
    @State private var localFolderName: String = ""
    @State private var privacyMode: SyncPrivacyMode
    @State private var exportPublicToApplePhotos: Bool = false
    @State private var direction: SyncDirectionMode = .twoWay
    @State private var conflictPolicy: ConflictResolutionPolicy = .newestWins
    @State private var propagateDeletes: Bool = true
    @State private var ignoreSystemJunk: Bool = true
    @State private var removeLocalCopyAfterPhotosImport: Bool = false
    @State private var isEnabled: Bool = true
    @State private var downgradeVerificationPin: String = ""
    @State private var folderEncryptionPassword: String = ""
    @State private var showFolderEncryptionPassword: Bool = false
    @State private var alreadyHasFolderPassword: Bool = false

    // SMB fields
    @State private var smbHost: String = ""
    @State private var smbPortText: String = "445"
    @State private var smbDomain: String = ""
    @State private var smbIsGuest: Bool = false
    @State private var smbUsername: String = ""
    @State private var smbPassword: String = ""
    @State private var smbShareName: String = ""
    @State private var smbSubpath: String = ""
    @State private var smbSelectedSubfolders: [String] = []
    @State private var discoveredShares: [String] = []
    @State private var isLoadingShares: Bool = false

    // Google Drive fields
    @State private var driveFolderId: String = "root"
    @State private var driveFolderName: String = "My Drive"
    @State private var driveSelectedSubfolders: [GoogleDriveSubfolderTarget] = []

    // Sheets & Alerts
    @State private var showSMBFolderPicker: Bool = false
    @State private var showDriveFolderPicker: Bool = false
    @State private var alertMessage: String? = nil
    @State private var showAlert: Bool = false

    init(existingPair: SyncPair? = nil, scopeMode: SyncPrivacyMode = .publicFolder) {
        self.existingPair = existingPair
        self.scopeMode = scopeMode
        self._privacyMode = State(initialValue: existingPair?.privacyMode ?? scopeMode)
    }

    private var currentSMBConfig: SMBConnectionConfig {
        SMBConnectionConfig(
            host: smbHost,
            port: Int(smbPortText) ?? 445,
            domain: smbDomain,
            shareName: smbShareName,
            remoteSubpath: smbSubpath,
            username: smbUsername,
            isGuest: smbIsGuest,
            selectedSubfolders: smbSelectedSubfolders.isEmpty ? nil : smbSelectedSubfolders
        )
    }

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Loại nguồn dữ liệu")) {
                    Picker("Nguồn đồng bộ", selection: $provider) {
                        ForEach(SyncProviderType.allCases) { p in
                            Text(p.displayName).tag(p)
                        }
                    }
                    .pickerStyle(SegmentedPickerStyle())

                    TextField("Tên gợi nhớ (ví dụ: Phim NAS, Tài liệu Drive)", text: $title)
                }

                if provider == .smb {
                    smbSection
                } else {
                    googleDriveSection
                }

                Section(
                    header: Text(
                        privacyMode == .privateVault
                        ? "Kho lưu trữ Tab Riêng tư (Mã hoá AES-256-GCM)"
                        : "Kho lưu trữ Tab Thư viện (Công khai)"
                    ),
                    footer: Text(
                        privacyMode == .privateVault
                        ? "Tất cả tệp đồng bộ về sẽ được mã hoá AES-256-GCM ngay trên ổ đĩa và chỉ hiển thị độc lập trong Tab 'Riêng tư' (ẩn hoàn toàn khỏi Tab Thư viện cũng như ứng dụng Ảnh/Tệp của iPad)."
                        : "Tệp đồng bộ về sẽ hiển thị độc lập tại Tab 'Thư viện' (Công khai)."
                    )
                ) {
                    HStack(spacing: 12) {
                        Image(systemName: privacyMode.systemIcon)
                            .font(.title3)
                            .foregroundColor(privacyMode == .privateVault ? .purple : .blue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(
                                privacyMode == .privateVault
                                ? "Thư mục Riêng tư • Mã hoá AES-256"
                                : "Thư mục Thư viện • Công khai"
                            )
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(privacyMode == .privateVault ? .purple : .blue)
                            Text(
                                privacyMode == .privateVault
                                ? "Quản lý độc lập bởi Passcode của Tab Riêng tư"
                                : "Quản lý độc lập bởi Passcode của Tab Thư viện"
                            )
                            .font(.caption)
                            .foregroundColor(.secondary)
                        }
                        Spacer()
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundColor(privacyMode == .privateVault ? .purple : .blue)
                    }
                    .padding(.vertical, 4)

                    TextField(
                        privacyMode == .privateVault
                        ? "Tên Album Riêng tư trên iPad (ví dụ: Bi_Mat)"
                        : "Tên Album Công khai trên iPad (ví dụ: Gia_Dinh)",
                        text: $localFolderName
                    )
                    .autocapitalization(.none)
                    .disableAutocorrection(true)

                    if privacyMode == .publicFolder {
                        Toggle("Đồng thời chép bản sao vào ứng dụng 'Ảnh' mặc định của Apple", isOn: $exportPublicToApplePhotos)
                    }
                }

                Section(
                    header: Text("Password mã hoá & khôi phục riêng của thư mục"),
                    footer: Text("Mật khẩu này dùng để mã hoá thư mục khi kích hoạt chế độ khẩn cấp 'Mã hoá và ẩn'. Khi dữ liệu đã ẩn, gõ đúng mật khẩu này vào ô Tìm kiếm ở tab tương ứng ('Thư viện' hoặc 'Riêng tư') để giải mã và khôi phục lại.")
                ) {
                    if alreadyHasFolderPassword {
                        HStack {
                            Image(systemName: "key.fill")
                                .foregroundColor(.green)
                            Text("Đã đặt Password mã hoá riêng (nhập bên dưới nếu muốn đổi mới)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }

                    HStack {
                        if showFolderEncryptionPassword {
                            TextField(alreadyHasFolderPassword ? "Nhập Password mới (để trống nếu giữ nguyên)" : "Đặt Password mã hoá & khôi phục riêng", text: $folderEncryptionPassword)
                                .autocapitalization(.none)
                                .disableAutocorrection(true)
                        } else {
                            SecureField(alreadyHasFolderPassword ? "Nhập Password mới (để trống nếu giữ nguyên)" : "Đặt Password mã hoá & khôi phục riêng", text: $folderEncryptionPassword)
                                .autocapitalization(.none)
                                .disableAutocorrection(true)
                        }

                        Button {
                            showFolderEncryptionPassword.toggle()
                        } label: {
                            Image(systemName: showFolderEncryptionPassword ? "eye.slash.fill" : "eye.fill")
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.borderless)
                    }
                }

                Section(header: Text("Cơ chế đồng bộ")) {
                    Picker("Chiều đồng bộ", selection: $direction) {
                        ForEach(SyncDirectionMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }

                    if direction == .twoWay {
                        Picker("Khi sửa cả 2 nơi", selection: $conflictPolicy) {
                            ForEach(ConflictResolutionPolicy.allCases) { policy in
                                Text(policy.displayName).tag(policy)
                            }
                        }
                    }

                    Toggle("Đồng bộ lệnh xoá 2 chiều", isOn: $propagateDeletes)
                    Toggle("Bỏ qua file rác (desktop.ini, .DS_Store, Thumbs.db)", isOn: $ignoreSystemJunk)
                    Toggle("Kích hoạt cấu hình này", isOn: $isEnabled)
                }
            }
            .navigationTitle(
                existingPair == nil
                ? (privacyMode == .privateVault ? "Thêm thư mục Riêng tư" : "Thêm thư mục Công khai")
                : "Sửa cấu hình đồng bộ"
            )
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Huỷ") {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") {
                        saveConfiguration()
                    }
                }
            }
            .onAppear(perform: populateExisting)
            .sheet(isPresented: $showSMBFolderPicker) {
                SMBFolderPickerView(
                    config: currentSMBConfig,
                    password: smbPassword
                ) { chosenParentSubpath, chosenChildSubfolders in
                    let oldShareSanitized = SyncPair.sanitizeFolderName(self.smbShareName)
                    self.smbSubpath = chosenParentSubpath
                    self.smbSelectedSubfolders = chosenChildSubfolders
                    let targetLabel = self.currentSMBConfig.shortTargetPath
                    let suggestedLeaf: String
                    if chosenChildSubfolders.count == 1, let onlyChild = chosenChildSubfolders.first {
                        suggestedLeaf = onlyChild
                    } else {
                        suggestedLeaf = chosenParentSubpath.split(separator: "/").last.map(String.init) ?? self.smbShareName
                    }
                    if localFolderName.isEmpty || localFolderName.caseInsensitiveCompare(oldShareSanitized) == .orderedSame {
                        self.localFolderName = SyncPair.sanitizeFolderName(suggestedLeaf)
                    }
                    if title.isEmpty ||
                        title.caseInsensitiveCompare(self.smbShareName) == .orderedSame ||
                        title.caseInsensitiveCompare("SMB \(self.smbShareName)") == .orderedSame {
                        if !chosenChildSubfolders.isEmpty {
                            self.title = "SMB \(targetLabel) (\(chosenChildSubfolders.count) mục)"
                        } else {
                            self.title = "SMB \(targetLabel)"
                        }
                    }
                }
            }
            .sheet(isPresented: $showDriveFolderPicker) {
                GoogleDriveFolderPickerView(initialSelectedSubfolders: driveSelectedSubfolders) { chosenId, chosenPath, chosenChildren in
                    self.driveFolderId = chosenId
                    self.driveFolderName = chosenPath
                    self.driveSelectedSubfolders = chosenChildren
                    let leaf = chosenPath.split(separator: "/").last?.trimmingCharacters(in: .whitespaces) ?? "GoogleDrive"
                    if localFolderName.isEmpty {
                        self.localFolderName = SyncPair.sanitizeFolderName(leaf)
                    }
                    if title.isEmpty {
                        if !chosenChildren.isEmpty {
                            self.title = "Drive - \(leaf) (\(chosenChildren.count) mục)"
                        } else {
                            self.title = "Drive - \(leaf)"
                        }
                    }
                }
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

    private var smbSection: some View {
        Section(header: Text("Kết nối máy chủ SMB (Windows / NAS / Router)")) {
            HStack {
                Text("IP / Host")
                    .frame(width: 90, alignment: .leading)
                TextField("192.168.1.100", text: $smbHost)
                    .keyboardType(.URL)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
            }

            HStack {
                Text("Cổng (Port)")
                    .frame(width: 90, alignment: .leading)
                TextField("445", text: $smbPortText)
                    .keyboardType(.numberPad)
            }

            Toggle("Đăng nhập khách (Guest / Không mật khẩu)", isOn: $smbIsGuest)

            if !smbIsGuest {
                TextField("Tài khoản (Username)", text: $smbUsername)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                SecureField("Mật khẩu (Password)", text: $smbPassword)
                TextField("Domain / Workgroup (tuỳ chọn)", text: $smbDomain)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
            }

            HStack {
                TextField("Tên Share gốc (ví dụ: Share, Data)", text: $smbShareName)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)

                Button {
                    fetchSMBShares()
                } label: {
                    if isLoadingShares {
                        ProgressView()
                    } else {
                        Text("Tìm Share")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(smbHost.trimmingCharacters(in: .whitespaces).isEmpty || isLoadingShares)
            }

            if !discoveredShares.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(discoveredShares, id: \.self) { share in
                            Button(share) {
                                if smbShareName != share {
                                    smbShareName = share
                                    smbSelectedSubfolders.removeAll()
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(currentSMBConfig.shareName == share ? .blue : .secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            TextField("Thư mục con (ví dụ: Image hoặc Share/Image)", text: $smbSubpath)
                .autocapitalization(.none)
                .disableAutocorrection(true)

            Button {
                let normalized = currentSMBConfig
                smbShareName = normalized.shareName
                smbSubpath = normalized.remoteSubpath
                showSMBFolderPicker = true
            } label: {
                HStack {
                    Image(systemName: "folder.badge.gearshape")
                    Text("Quét thư mục \(currentSMBConfig.shortTargetPath) (nhấn giữ chọn nhiều)...")
                }
            }
            .disabled(smbHost.trimmingCharacters(in: .whitespaces).isEmpty || currentSMBConfig.shareName.trimmingCharacters(in: .whitespaces).isEmpty)

            if !smbSelectedSubfolders.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Chỉ đồng bộ \(smbSelectedSubfolders.count) thư mục con đã chọn:")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.accentColor)
                        Spacer()
                        Button("Bỏ lọc") {
                            smbSelectedSubfolders.removeAll()
                        }
                        .font(.caption)
                        .foregroundColor(.red)
                    }
                    Text(smbSelectedSubfolders.joined(separator: " • "))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 4)
            }
        }
    }

    private var googleDriveSection: some View {
        Section(header: Text("Thư mục Google Drive")) {
            HStack {
                Image(systemName: googleAuth.isSignedIn ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .foregroundColor(googleAuth.isSignedIn ? .green : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(googleAuth.isSignedIn ? googleAuth.signedInEmail : "Chưa đăng nhập Google Drive")
                        .font(.subheadline)
                    if !googleAuth.isSignedIn {
                        Text("Hãy cấu hình OAuth Client ID ở tab Cài đặt hoặc bấm Đăng nhập bên dưới.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }

            if !googleAuth.isSignedIn {
                Button("Đăng nhập Google Drive ngay") {
                    Task {
                        do {
                            try await googleAuth.signInInteractive()
                        } catch {
                            alertMessage = error.localizedDescription
                            showAlert = true
                        }
                    }
                }
            }

            HStack {
                Text("Thư mục chọn:")
                    .foregroundColor(.secondary)
                Spacer()
                Text(driveFolderName)
                    .fontWeight(.medium)
            }

            Button {
                showDriveFolderPicker = true
            } label: {
                HStack {
                    Image(systemName: "folder.fill.badge.person.crop")
                    Text("Duyệt chọn thư mục trên Google Drive (nhấn giữ chọn nhiều)...")
                }
            }
            .disabled(!googleAuth.isSignedIn)

            if !driveSelectedSubfolders.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Chỉ đồng bộ \(driveSelectedSubfolders.count) thư mục con đã chọn:")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.blue)
                        Spacer()
                        Button("Bỏ lọc") {
                            driveSelectedSubfolders.removeAll()
                        }
                        .font(.caption)
                        .foregroundColor(.red)
                    }
                    Text(driveSelectedSubfolders.map(\.folderName).joined(separator: " • "))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 4)
            }

            HStack {
                Text("Folder ID")
                    .font(.caption)
                    .foregroundColor(.secondary)
                TextField("root hoặc ID thư mục", text: $driveFolderId)
                    .font(.caption)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
            }
        }
    }

    private func populateExisting() {
        guard let p = existingPair else {
            privacyMode = scopeMode
            return
        }
        pairId = p.id
        title = p.title
        provider = p.provider
        localFolderName = p.localFolderName
        privacyMode = p.privacyMode
        exportPublicToApplePhotos = p.exportPublicToApplePhotos
        direction = p.direction
        conflictPolicy = p.conflictPolicy
        propagateDeletes = p.propagateDeletes
        ignoreSystemJunk = p.ignoreSystemJunk
        removeLocalCopyAfterPhotosImport = p.removeLocalCopyAfterPhotosImport
        isEnabled = p.isEnabled
        alreadyHasFolderPassword = CloakedArchiveService.shared.hasConfiguredEncryptionPassword(for: p.id)

        if let smb = p.smbConfig {
            smbHost = smb.host
            smbPortText = "\(smb.port)"
            smbDomain = smb.domain
            smbShareName = smb.shareName
            smbSubpath = smb.remoteSubpath
            smbSelectedSubfolders = smb.selectedSubfolders ?? []
            smbUsername = smb.username
            smbIsGuest = smb.isGuest
            smbPassword = SMBClientService.loadPassword(for: p.id)
        }

        if let gd = p.driveConfig {
            driveFolderId = gd.folderId
            driveFolderName = gd.folderName
            driveSelectedSubfolders = gd.selectedSubfolders ?? []
        }
    }

    private func fetchSMBShares() {
        isLoadingShares = true
        let cfg = currentSMBConfig
        let pwd = smbPassword
        Task {
            do {
                let shares = try await SMBClientService.listShares(config: cfg, password: pwd)
                await MainActor.run {
                    self.discoveredShares = shares
                    if self.smbShareName.isEmpty, let first = shares.first {
                        self.smbShareName = first
                    }
                    self.isLoadingShares = false
                }
            } catch {
                await MainActor.run {
                    self.isLoadingShares = false
                    self.alertMessage = "Không quét được Share SMB: \(error.localizedDescription)"
                    self.showAlert = true
                }
            }
        }
    }

    private func saveConfiguration() {
        let trimmedEncPwd = folderEncryptionPassword.trimmingCharacters(in: .whitespacesAndNewlines)
        if !alreadyHasFolderPassword && trimmedEncPwd.isEmpty {
            alertMessage = "Vui lòng đặt một Password mã hoá & khôi phục riêng cho thư mục này."
            showAlert = true
            return
        }

        if existingPair?.privacyMode == .privateVault && privacyMode == .publicFolder && lockManager.isPrivatePasscodeSet {
            guard lockManager.matchesPrivatePasscode(downgradeVerificationPin) else {
                alertMessage = "Vui lòng nhập đúng Passcode Thư viện Riêng tư (Tầng 3) để chuyển thư mục mã hoá sang Công khai."
                showAlert = true
                return
            }
        }

        let normalizedSMB = currentSMBConfig
        if provider == .smb {
            guard normalizedSMB.normalizedServerURL != nil else {
                alertMessage = "Vui lòng nhập địa chỉ IP hoặc Hostname của máy chủ SMB."
                showAlert = true
                return
            }
            guard !normalizedSMB.shareName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                alertMessage = "Vui lòng nhập hoặc tìm chọn tên Share trên máy chủ SMB."
                showAlert = true
                return
            }
        }

        let fallbackLocal: String
        let fallbackTitle: String
        if provider == .smb {
            let leaf: String
            if let subs = normalizedSMB.selectedSubfolders, subs.count == 1, let only = subs.first {
                leaf = only
            } else {
                leaf = normalizedSMB.remoteSubpath.split(separator: "/").last.map(String.init) ?? normalizedSMB.shareName
            }
            fallbackLocal = leaf.isEmpty ? "SMB_Folder" : leaf
            if let subs = normalizedSMB.selectedSubfolders, !subs.isEmpty {
                fallbackTitle = "SMB \(normalizedSMB.shortTargetPath) (\(subs.count) mục)"
            } else {
                fallbackTitle = "SMB \(normalizedSMB.shortTargetPath)"
            }
        } else {
            let leaf = driveFolderName.split(separator: "/").last?.trimmingCharacters(in: .whitespaces) ?? "MyDrive"
            fallbackLocal = "Drive_\(leaf)"
            if !driveSelectedSubfolders.isEmpty {
                fallbackTitle = "Drive - \(leaf) (\(driveSelectedSubfolders.count) mục)"
            } else {
                fallbackTitle = "Drive - \(leaf)"
            }
        }

        let trimmedUserLocal = localFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        let shouldReplaceShareOnlyLocal = (
            provider == .smb &&
            !normalizedSMB.remoteSubpath.isEmpty &&
            trimmedUserLocal.caseInsensitiveCompare(normalizedSMB.shareName) == .orderedSame
        )
        let finalLocal = SyncPair.sanitizeFolderName(
            (trimmedUserLocal.isEmpty || shouldReplaceShareOnlyLocal) ? fallbackLocal : trimmedUserLocal
        )

        let trimmedUserTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let shouldReplaceShareOnlyTitle = (
            provider == .smb &&
            !normalizedSMB.remoteSubpath.isEmpty &&
            (trimmedUserTitle.caseInsensitiveCompare(normalizedSMB.shareName) == .orderedSame ||
             trimmedUserTitle.caseInsensitiveCompare("SMB \(normalizedSMB.shareName)") == .orderedSame)
        )
        let finalTitle = (trimmedUserTitle.isEmpty || shouldReplaceShareOnlyTitle) ? fallbackTitle : trimmedUserTitle

        let pair = SyncPair(
            id: pairId,
            title: finalTitle,
            provider: provider,
            localFolderName: finalLocal,
            privacyMode: privacyMode,
            direction: direction,
            conflictPolicy: conflictPolicy,
            propagateDeletes: propagateDeletes,
            ignoreSystemJunk: ignoreSystemJunk,
            exportPublicToApplePhotos: privacyMode == .publicFolder ? exportPublicToApplePhotos : false,
            removeLocalCopyAfterPhotosImport: false,
            isEnabled: isEnabled,
            smbConfig: provider == .smb ? normalizedSMB : nil,
            driveConfig: provider == .googleDrive
                ? GoogleDriveFolderConfig(
                    folderId: driveFolderId,
                    folderName: driveFolderName,
                    selectedSubfolders: driveSelectedSubfolders.isEmpty ? nil : driveSelectedSubfolders
                )
                : nil,
            lastSyncDate: existingPair?.lastSyncDate,
            lastSyncSummary: existingPair?.lastSyncSummary,
            lastSyncSucceeded: existingPair?.lastSyncSucceeded
        )

        syncStore.upsertPair(
            pair,
            smbPassword: provider == .smb ? smbPassword : nil,
            folderEncryptionPassword: trimmedEncPwd.isEmpty ? nil : trimmedEncPwd
        )
        presentationMode.wrappedValue.dismiss()
    }
}
