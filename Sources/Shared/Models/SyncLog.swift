import Foundation

enum SyncActionKind: String, Codable, Sendable {
    case downloaded = "downloaded"
    case uploaded = "uploaded"
    case importedToPhotos = "imported_to_photos"
    case deletedLocal = "deleted_local"
    case deletedRemote = "deleted_remote"
    case conflictResolved = "conflict_resolved"
    case skippedQuota = "skipped_quota"
    case error = "error"

    var label: String {
        switch self {
        case .downloaded: return "Tải về iPad"
        case .uploaded: return "Đẩy lên nguồn"
        case .importedToPhotos: return "Lưu vào ứng dụng Ảnh"
        case .deletedLocal: return "Xoá trên iPad"
        case .deletedRemote: return "Xoá trên nguồn"
        case .conflictResolved: return "Xử lý xung đột"
        case .skippedQuota: return "Dừng do sắp đầy bộ nhớ"
        case .error: return "Lỗi"
        }
    }

    var systemIcon: String {
        switch self {
        case .downloaded: return "arrow.down.circle.fill"
        case .uploaded: return "arrow.up.circle.fill"
        case .importedToPhotos: return "photo.on.rectangle.angled"
        case .deletedLocal: return "trash.circle"
        case .deletedRemote: return "trash.slash.circle"
        case .conflictResolved: return "exclamationmark.arrow.triangle.2.circlepath"
        case .skippedQuota: return "externaldrive.badge.exclamationmark"
        case .error: return "xmark.octagon.fill"
        }
    }
}

struct SyncFileEvent: Identifiable, Codable, Sendable {
    var id: UUID
    var timestamp: Date
    var relativePath: String
    var action: SyncActionKind
    var bytesTransferred: Int64
    var detail: String?

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        relativePath: String,
        action: SyncActionKind,
        bytesTransferred: Int64 = 0,
        detail: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.relativePath = relativePath
        self.action = action
        self.bytesTransferred = bytesTransferred
        self.detail = detail
    }
}

struct SyncRunRecord: Identifiable, Codable, Sendable {
    var id: UUID
    var pairId: UUID
    var pairTitle: String
    var provider: SyncProviderType
    var privacyMode: SyncPrivacyMode? = nil
    var startedAt: Date
    var finishedAt: Date
    var downloadedCount: Int
    var uploadedCount: Int
    var deletedCount: Int
    var errorCount: Int
    var bytesDownloaded: Int64
    var bytesUploaded: Int64
    var succeeded: Bool
    var summaryMessage: String
    var events: [SyncFileEvent]
}
