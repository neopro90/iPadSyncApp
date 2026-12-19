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

    init(
        host: String = "",
        port: Int = 445,
        domain: String = "",
        shareName: String = "",
        remoteSubpath: String = "",
        username: String = "",
        isGuest: Bool = false
    ) {
        self.host = host
        self.port = port
        self.domain = domain
        self.shareName = shareName
        self.remoteSubpath = RemoteItem.normalizeRelativePath(remoteSubpath)
        self.username = username
        self.isGuest = isGuest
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
        if sub.isEmpty {
            return "\\\\\(host)\\\(shareName)"
        }
        return "\\\\\(host)\\\(shareName)\\\(sub.replacingOccurrences(of: "/", with: "\\"))"
    }
}

struct GoogleDriveFolderConfig: Codable, Equatable, Sendable {
    var folderId: String
    var folderName: String

    init(folderId: String = "root", folderName: String = "My Drive") {
        self.folderId = folderId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "root" : folderId.trimmingCharacters(in: .whitespacesAndNewlines)
        self.folderName = folderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "My Drive" : folderName
    }
}

struct SyncPair: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var title: String
    var provider: SyncProviderType
    var localFolderName: String
    var direction: SyncDirectionMode
    var conflictPolicy: ConflictResolutionPolicy
    var propagateDeletes: Bool
    var ignoreSystemJunk: Bool
    var isEnabled: Bool
    var smbConfig: SMBConnectionConfig?
    var driveConfig: GoogleDriveFolderConfig?
    var lastSyncDate: Date?
    var lastSyncSummary: String?
    var lastSyncSucceeded: Bool?

    init(
        id: UUID = UUID(),
        title: String,
        provider: SyncProviderType,
        localFolderName: String,
        direction: SyncDirectionMode = .twoWay,
        conflictPolicy: ConflictResolutionPolicy = .newestWins,
        propagateDeletes: Bool = true,
        ignoreSystemJunk: Bool = true,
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
        self.direction = direction
        self.conflictPolicy = conflictPolicy
        self.propagateDeletes = propagateDeletes
        self.ignoreSystemJunk = ignoreSystemJunk
        self.isEnabled = isEnabled
        self.smbConfig = smbConfig
        self.driveConfig = driveConfig
        self.lastSyncDate = lastSyncDate
        self.lastSyncSummary = lastSyncSummary
        self.lastSyncSucceeded = lastSyncSucceeded
    }

    var remoteDescription: String {
        switch provider {
        case .smb:
            return smbConfig?.displayPath ?? "SMB"
        case .googleDrive:
            let name = driveConfig?.folderName ?? "My Drive"
            return "Google Drive / \(name)"
        }
    }

    var localFolderURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent(SyncPair.sanitizeFolderName(localFolderName), isDirectory: true)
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
