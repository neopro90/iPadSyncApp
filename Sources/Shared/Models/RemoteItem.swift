import Foundation

struct RemoteItem: Identifiable, Equatable, Hashable, Sendable {
    var id: String {
        relativePath.isEmpty ? name : relativePath
    }

    let name: String
    /// Relative path from the configured sync root using forward slashes (e.g. "Photos/2026/a.jpg").
    let relativePath: String
    let isDirectory: Bool
    let size: Int64
    let modifiedDate: Date?
    /// Provider-specific unique identifier (e.g. Google Drive file ID). Nil for SMB.
    let remoteId: String?
    let md5Checksum: String?
    let mimeType: String?

    init(
        name: String,
        relativePath: String,
        isDirectory: Bool,
        size: Int64 = 0,
        modifiedDate: Date? = nil,
        remoteId: String? = nil,
        md5Checksum: String? = nil,
        mimeType: String? = nil
    ) {
        self.name = name
        self.relativePath = RemoteItem.normalizeRelativePath(relativePath)
        self.isDirectory = isDirectory
        self.size = size
        self.modifiedDate = modifiedDate
        self.remoteId = remoteId
        self.md5Checksum = md5Checksum
        self.mimeType = mimeType
    }

    static func normalizeRelativePath(_ raw: String) -> String {
        let nfc = raw.precomposedStringWithCanonicalMapping
        let unified = nfc.replacingOccurrences(of: "\\", with: "/")
        let parts = unified
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { String($0).precomposedStringWithCanonicalMapping }
        return parts.joined(separator: "/")
    }

    static func canonicalLookupKey(_ relativePath: String) -> String {
        normalizeRelativePath(relativePath).lowercased()
    }

    static func isSystemJunkFile(name: String) -> Bool {
        let lower = name.lowercased()
        if lower == "desktop.ini" || lower == "thumbs.db" || lower == ".ds_store" || lower == ".ipadsync_keep" {
            return true
        }
        if lower.hasPrefix("._") || lower.hasPrefix("~$") {
            return true
        }
        return false
    }
}
