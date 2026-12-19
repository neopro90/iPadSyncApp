import Foundation

struct ManifestEntry: Codable, Equatable, Sendable {
    var relativePath: String
    var size: Int64
    var localModified: Date
    var remoteModified: Date
    var remoteId: String?
    var md5Checksum: String?
    var sha256Hash: String?
    var skippedAsDuplicate: Bool?
    var photoAssetId: String?
    var offloadedToPhotos: Bool?

    init(
        relativePath: String,
        size: Int64,
        localModified: Date,
        remoteModified: Date,
        remoteId: String? = nil,
        md5Checksum: String? = nil,
        sha256Hash: String? = nil,
        skippedAsDuplicate: Bool? = nil,
        photoAssetId: String? = nil,
        offloadedToPhotos: Bool? = nil
    ) {
        self.relativePath = RemoteItem.normalizeRelativePath(relativePath)
        self.size = size
        self.localModified = localModified
        self.remoteModified = remoteModified
        self.remoteId = remoteId
        self.md5Checksum = md5Checksum
        self.sha256Hash = sha256Hash
        self.skippedAsDuplicate = skippedAsDuplicate
        self.photoAssetId = photoAssetId
        self.offloadedToPhotos = offloadedToPhotos
    }
}

struct SyncManifest: Codable, Sendable {
    var pairId: UUID
    var updatedAt: Date
    var entries: [String: ManifestEntry]

    init(pairId: UUID, updatedAt: Date = Date(), entries: [String: ManifestEntry] = [:]) {
        self.pairId = pairId
        self.updatedAt = updatedAt
        self.entries = entries
    }

    private static func manifestsDirectoryURL() throws -> URL {
        let dir = try VaultStorageConfig.appSupportMetadataDirectoryURL()
            .appendingPathComponent("Manifests", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    static func fileURL(for pairId: UUID) throws -> URL {
        try manifestsDirectoryURL().appendingPathComponent("\(pairId.uuidString).json")
    }

    static func load(for pairId: UUID) -> SyncManifest {
        do {
            let url = try fileURL(for: pairId)
            guard FileManager.default.fileExists(atPath: url.path) else {
                return SyncManifest(pairId: pairId)
            }
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(SyncManifest.self, from: data)
        } catch {
            return SyncManifest(pairId: pairId)
        }
    }

    func save() throws {
        let url = try SyncManifest.fileURL(for: pairId)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(self)
        try data.write(to: url, options: .atomic)
    }

    static func delete(for pairId: UUID) {
        if let url = try? fileURL(for: pairId),
           FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
