import Foundation

enum SyncProviderType: String, Codable, CaseIterable, Identifiable, Sendable {
    case smb = "smb"
    case googleDrive = "google_drive"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .smb:
            return "SMB / Mạng LAN (Windows, NAS, Router)"
        case .googleDrive:
            return "Google Drive"
        }
    }

    var shortName: String {
        switch self {
        case .smb: return "SMB"
        case .googleDrive: return "Google Drive"
        }
    }

    var systemIcon: String {
        switch self {
        case .smb: return "externaldrive.connected.to.line.below"
        case .googleDrive: return "icloud.and.arrow.up"
        }
    }
}

enum SyncPrivacyMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case publicFolder = "apple_photos_public"
    case privateVault = "private_vault"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .publicFolder:
            return "1. Công khai (Đồng bộ vào Thư viện Công khai)"
        case .privateVault:
            return "2. Riêng tư (Mã hoá AES-256 vào Thư viện Riêng tư có Passcode riêng)"
        }
    }

    var shortBadge: String {
        switch self {
        case .publicFolder:
            return "Công khai"
        case .privateVault:
            return "Riêng tư (Mã hoá)"
        }
    }

    var systemIcon: String {
        switch self {
        case .publicFolder:
            return "photo.on.rectangle"
        case .privateVault:
            return "lock.shield.fill"
        }
    }
}

enum SyncDirectionMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case twoWay = "two_way"
    case downloadOnly = "download_only"
    case uploadOnly = "upload_only"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .twoWay:
            return "Đồng bộ 2 chiều (iPad <-> Nguồn)"
        case .downloadOnly:
            return "1 chiều: Chỉ tải về iPad"
        case .uploadOnly:
            return "1 chiều: Chỉ đẩy từ iPad lên"
        }
    }
}

enum ConflictResolutionPolicy: String, Codable, CaseIterable, Identifiable, Sendable {
    case newestWins = "newest_wins"
    case keepBoth = "keep_both"
    case preferRemote = "prefer_remote"
    case preferLocal = "prefer_local"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .newestWins:
            return "Ưu tiên bản sửa mới hơn"
        case .keepBoth:
            return "Giữ cả 2 bản (đổi tên bản xung đột)"
        case .preferRemote:
            return "Ưu tiên bản trên SMB / Google Drive"
        case .preferLocal:
            return "Ưu tiên bản trên iPad"
        }
    }
}

struct SMBConnectionConfig: Codable, Equatable, Sendable {
    var host: String
    var port: Int
    var domain: String
    var shareName: String
    var remoteSubpath: String
    var username: String
    var isGuest: Bool
    /// Optional whitelist of immediate child folder names inside `remoteSubpath` chosen via long-press multi-select.
    var selectedSubfolders: [String]?

    init(
        host: String = "",
        port: Int = 445,
        domain: String = "",
        shareName: String = "",
        remoteSubpath: String = "",
        username: String = "",
        isGuest: Bool = false,
        selectedSubfolders: [String]? = nil
    ) {
        let parsed = SMBConnectionConfig.cleanShareAndSubpath(rawShare: shareName, rawSubpath: remoteSubpath)
        self.host = host
        self.port = port
        self.domain = domain
        self.shareName = parsed.share
        self.remoteSubpath = parsed.subpath
        self.username = username
        self.isGuest = isGuest
        let cleanedSubs = selectedSubfolders?
            .map { RemoteItem.normalizeRelativePath($0) }
            .filter { !$0.isEmpty }
        self.selectedSubfolders = (cleanedSubs?.isEmpty == false) ? cleanedSubs : nil
    }

    enum CodingKeys: String, CodingKey {
        case host, port, domain, shareName, remoteSubpath, username, isGuest, selectedSubfolders
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawHost = try c.decode(String.self, forKey: .host)
        let rawPort = try c.decodeIfPresent(Int.self, forKey: .port) ?? 445
        let rawDomain = try c.decodeIfPresent(String.self, forKey: .domain) ?? ""
        let rawShare = try c.decode(String.self, forKey: .shareName)
        let rawSub = try c.decodeIfPresent(String.self, forKey: .remoteSubpath) ?? ""
        let rawUser = try c.decodeIfPresent(String.self, forKey: .username) ?? ""
        let rawGuest = try c.decodeIfPresent(Bool.self, forKey: .isGuest) ?? false
        let rawSelected = try c.decodeIfPresent([String].self, forKey: .selectedSubfolders)
        self.init(
            host: rawHost,
            port: rawPort,
            domain: rawDomain,
            shareName: rawShare,
            remoteSubpath: rawSub,
            username: rawUser,
            isGuest: rawGuest,
            selectedSubfolders: rawSelected
        )
    }

    /// Smartly normalizes user input such as `shareName = "Share", remoteSubpath = "Share/Image"` or `shareName = "Share/Image"`
    /// into `(share: "Share", subpath: "Image")` so AMSMB2 never looks for `Share/Share/Image` or gets stuck at `Share`.
    static func cleanShareAndSubpath(rawShare: String, rawSubpath: String) -> (share: String, subpath: String) {
        let normalizedShareInput = RemoteItem.normalizeRelativePath(rawShare)
        var share = normalizedShareInput
        var extraPrefixFromShare = ""

        if normalizedShareInput.contains("/") {
            let parts = normalizedShareInput.split(separator: "/").map(String.init)
            if let first = parts.first {
                share = first
                if parts.count > 1 {
                    extraPrefixFromShare = parts.dropFirst().joined(separator: "/")
                }
            }
        }

        var sub = RemoteItem.normalizeRelativePath(rawSubpath)
        // Strip Linux router mount prefix like "/mnt/sda1/Share/Image" if pasted directly
        if sub.lowercased().hasPrefix("mnt/") && !share.isEmpty {
            let segs = sub.split(separator: "/").map(String.init)
            if let shareIdx = segs.firstIndex(where: { $0.caseInsensitiveCompare(share) == .orderedSame }) {
                sub = segs.dropFirst(shareIdx + 1).joined(separator: "/")
            }
        }

        // Strip redundant leading "<ShareName>/" when user wrote "Share/Image" inside the Subfolder field of Share "Share"
        if !share.isEmpty {
            let lowerSub = sub.lowercased()
            let lowerSharePrefix = share.lowercased() + "/"
            if lowerSub.hasPrefix(lowerSharePrefix) {
                sub = String(sub.dropFirst(lowerSharePrefix.count))
                sub = RemoteItem.normalizeRelativePath(sub)
            } else if lowerSub == share.lowercased() {
                sub = ""
            }
        }

        if !extraPrefixFromShare.isEmpty {
            sub = sub.isEmpty ? extraPrefixFromShare : "\(extraPrefixFromShare)/\(sub)"
        }

        return (share, sub)
    }

    /// Clean human-readable target path starting from Share name, e.g. `"Share/Image"` or `"Share"`.
    var shortTargetPath: String {
        let cleanShare = shareName.trimmingCharacters(in: .whitespacesAndNewlines)
        let sub = RemoteItem.normalizeRelativePath(remoteSubpath)
        if cleanShare.isEmpty {
            return sub.isEmpty ? "SMB" : sub
        }
        return sub.isEmpty ? cleanShare : "\(cleanShare)/\(sub)"
    }

    var normalizedServerURL: URL? {
        var cleaned = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.lowercased().hasPrefix("smb://") {
            cleaned = String(cleaned.dropFirst(6))
        }
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "/\\"))
        if let slashIdx = cleaned.firstIndex(of: "/") {
            cleaned = String(cleaned[..<slashIdx])
        }
        guard !cleaned.isEmpty else { return nil }
        if cleaned.contains(":") || port == 445 || port <= 0 {
            return URL(string: "smb://\(cleaned)")
        } else {
            return URL(string: "smb://\(cleaned):\(port)")
        }
    }

    var displayPath: String {
        let sub = RemoteItem.normalizeRelativePath(remoteSubpath)
        let base = sub.isEmpty
            ? "\\\\\(host)\\\(shareName)"
            : "\\\\\(host)\\\(shareName)\\\(sub.replacingOccurrences(of: "/", with: "\\"))"
        if let selected = selectedSubfolders, !selected.isEmpty {
            let preview = selected.prefix(3).joined(separator: ", ")
            let suffix = selected.count > 3 ? ", ..." : ""
            return "\(base) [\(selected.count) thư mục: \(preview)\(suffix)]"
        }
        return base
    }
}

struct GoogleDriveSubfolderTarget: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id: String { folderId }
    var folderId: String
    var folderName: String
}

struct GoogleDriveFolderConfig: Codable, Equatable, Sendable {
    var folderId: String
    var folderName: String
    /// Optional whitelist of immediate child folders inside `folderId` chosen via long-press multi-select.
    var selectedSubfolders: [GoogleDriveSubfolderTarget]?

    init(
        folderId: String = "root",
        folderName: String = "My Drive",
        selectedSubfolders: [GoogleDriveSubfolderTarget]? = nil
    ) {
        let trimmedId = folderId.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.folderId = trimmedId.isEmpty ? "root" : trimmedId
        self.folderName = trimmedName.isEmpty ? "My Drive" : trimmedName
        self.selectedSubfolders = (selectedSubfolders?.isEmpty == false) ? selectedSubfolders : nil
    }
}

struct SyncPair: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var title: String
    var provider: SyncProviderType
    var localFolderName: String
    var privacyMode: SyncPrivacyMode
    var direction: SyncDirectionMode
    var conflictPolicy: ConflictResolutionPolicy
    var propagateDeletes: Bool
    var ignoreSystemJunk: Bool
    var exportPublicToApplePhotos: Bool
    var removeLocalCopyAfterPhotosImport: Bool
    var isEnabled: Bool
    var smbConfig: SMBConnectionConfig?
    var driveConfig: GoogleDriveFolderConfig?
    var lastSyncDate: Date?
    var lastSyncSummary: String?
    var lastSyncSucceeded: Bool?

    var autoSaveToPhotosApp: Bool {
        privacyMode == .publicFolder && exportPublicToApplePhotos
    }

    enum CodingKeys: String, CodingKey {
        case id, title, provider, localFolderName, privacyMode, direction, conflictPolicy
        case propagateDeletes, ignoreSystemJunk, autoSaveToPhotosApp, exportPublicToApplePhotos, removeLocalCopyAfterPhotosImport
        case isEnabled, smbConfig, driveConfig, lastSyncDate, lastSyncSummary, lastSyncSucceeded
    }

    init(
        id: UUID = UUID(),
        title: String,
        provider: SyncProviderType,
        localFolderName: String,
        privacyMode: SyncPrivacyMode = .publicFolder,
        direction: SyncDirectionMode = .twoWay,
        conflictPolicy: ConflictResolutionPolicy = .newestWins,
        propagateDeletes: Bool = true,
        ignoreSystemJunk: Bool = true,
        exportPublicToApplePhotos: Bool = false,
        removeLocalCopyAfterPhotosImport: Bool = false,
        isEnabled: Bool = true,
        smbConfig: SMBConnectionConfig? = nil,
        driveConfig: GoogleDriveFolderConfig? = nil,
        lastSyncDate: Date? = nil,
        lastSyncSummary: String? = nil,
        lastSyncSucceeded: Bool? = nil
    ) {
        self.id = id
        self.title = title
        self.provider = provider
        self.localFolderName = SyncPair.sanitizeFolderName(localFolderName)
        self.privacyMode = privacyMode
        self.direction = direction
        self.conflictPolicy = conflictPolicy
        self.propagateDeletes = propagateDeletes
        self.ignoreSystemJunk = ignoreSystemJunk
        self.exportPublicToApplePhotos = exportPublicToApplePhotos
        self.removeLocalCopyAfterPhotosImport = removeLocalCopyAfterPhotosImport
        self.isEnabled = isEnabled
        self.smbConfig = smbConfig
        self.driveConfig = driveConfig
        self.lastSyncDate = lastSyncDate
        self.lastSyncSummary = lastSyncSummary
        self.lastSyncSucceeded = lastSyncSucceeded
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        provider = try c.decode(SyncProviderType.self, forKey: .provider)
        localFolderName = SyncPair.sanitizeFolderName(try c.decode(String.self, forKey: .localFolderName))
        if let rawPrivacy = try c.decodeIfPresent(String.self, forKey: .privacyMode) {
            privacyMode = (rawPrivacy == "private_vault") ? .privateVault : .publicFolder
        } else {
            privacyMode = .publicFolder
        }
        direction = try c.decodeIfPresent(SyncDirectionMode.self, forKey: .direction) ?? .twoWay
        conflictPolicy = try c.decodeIfPresent(ConflictResolutionPolicy.self, forKey: .conflictPolicy) ?? .newestWins
        propagateDeletes = try c.decodeIfPresent(Bool.self, forKey: .propagateDeletes) ?? true
        ignoreSystemJunk = try c.decodeIfPresent(Bool.self, forKey: .ignoreSystemJunk) ?? true
        exportPublicToApplePhotos = try c.decodeIfPresent(Bool.self, forKey: .exportPublicToApplePhotos) ?? false
        removeLocalCopyAfterPhotosImport = try c.decodeIfPresent(Bool.self, forKey: .removeLocalCopyAfterPhotosImport) ?? false
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        smbConfig = try c.decodeIfPresent(SMBConnectionConfig.self, forKey: .smbConfig)
        driveConfig = try c.decodeIfPresent(GoogleDriveFolderConfig.self, forKey: .driveConfig)
        lastSyncDate = try c.decodeIfPresent(Date.self, forKey: .lastSyncDate)
        lastSyncSummary = try c.decodeIfPresent(String.self, forKey: .lastSyncSummary)
        lastSyncSucceeded = try c.decodeIfPresent(Bool.self, forKey: .lastSyncSucceeded)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(provider, forKey: .provider)
        try c.encode(localFolderName, forKey: .localFolderName)
        try c.encode(privacyMode, forKey: .privacyMode)
        try c.encode(direction, forKey: .direction)
        try c.encode(conflictPolicy, forKey: .conflictPolicy)
        try c.encode(propagateDeletes, forKey: .propagateDeletes)
        try c.encode(ignoreSystemJunk, forKey: .ignoreSystemJunk)
        try c.encode(exportPublicToApplePhotos, forKey: .exportPublicToApplePhotos)
        try c.encode(removeLocalCopyAfterPhotosImport, forKey: .removeLocalCopyAfterPhotosImport)
        try c.encode(isEnabled, forKey: .isEnabled)
        try c.encodeIfPresent(smbConfig, forKey: .smbConfig)
        try c.encodeIfPresent(driveConfig, forKey: .driveConfig)
        try c.encodeIfPresent(lastSyncDate, forKey: .lastSyncDate)
        try c.encodeIfPresent(lastSyncSummary, forKey: .lastSyncSummary)
        try c.encodeIfPresent(lastSyncSucceeded, forKey: .lastSyncSucceeded)
    }

    /// Accurate label shown during scanning so an SMB subfolder like `Share/Image` never displays just `"Share"`.
    var displayScanTarget: String {
        if provider == .smb, let smb = smbConfig {
            let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let shareOnly = smb.shareName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !smb.remoteSubpath.isEmpty &&
                (trimmedTitle.isEmpty ||
                 trimmedTitle.caseInsensitiveCompare(shareOnly) == .orderedSame ||
                 trimmedTitle.caseInsensitiveCompare("SMB \(shareOnly)") == .orderedSame ||
                 trimmedTitle.caseInsensitiveCompare("SMB_\(shareOnly)") == .orderedSame) {
                return smb.shortTargetPath
            }
        }
        return title
    }

    var remoteDescription: String {
        switch provider {
        case .smb:
            return smbConfig?.displayPath ?? "SMB"
        case .googleDrive:
            let name = driveConfig?.folderName ?? "My Drive"
            if let subs = driveConfig?.selectedSubfolders, !subs.isEmpty {
                let preview = subs.prefix(3).map(\.folderName).joined(separator: ", ")
                let suffix = subs.count > 3 ? ", ..." : ""
                return "Google Drive / \(name) [\(subs.count) thư mục: \(preview)\(suffix)]"
            }
            return "Google Drive / \(name)"
        }
    }

    /// Set of top-level subfolder names allowed when selective multi-folder sync is active; nil means sync entire target root.
    var allowedTopLevelSubfolders: Set<String>? {
        switch provider {
        case .smb:
            guard let subs = smbConfig?.selectedSubfolders, !subs.isEmpty else { return nil }
            return Set(subs.map { RemoteItem.normalizeRelativePath($0) })
        case .googleDrive:
            guard let subs = driveConfig?.selectedSubfolders, !subs.isEmpty else { return nil }
            return Set(subs.map { $0.folderName.replacingOccurrences(of: "/", with: "_") })
        }
    }

    var localFolderURL: URL {
        let sanitized = SyncPair.sanitizeFolderName(localFolderName)
        switch privacyMode {
        case .privateVault:
            return VaultStorageConfig.privateVaultFoldersRootURL()
                .appendingPathComponent(sanitized, isDirectory: true)
        case .publicFolder:
            return VaultStorageConfig.publicDocumentsRootURL()
                .appendingPathComponent(sanitized, isDirectory: true)
        }
    }

    var alternateStorageFolderURL: URL {
        let sanitized = SyncPair.sanitizeFolderName(localFolderName)
        switch privacyMode {
        case .privateVault:
            return VaultStorageConfig.publicDocumentsRootURL()
                .appendingPathComponent(sanitized, isDirectory: true)
        case .publicFolder:
            return VaultStorageConfig.privateVaultFoldersRootURL()
                .appendingPathComponent(sanitized, isDirectory: true)
        }
    }

    static func sanitizeFolderName(_ raw: String) -> String {
        let illegal = CharacterSet(charactersIn: "/\\:*?\"<>|")
        let cleaned = raw
            .components(separatedBy: illegal)
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "SyncedFolder" : cleaned
    }
}
