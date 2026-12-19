import Foundation

enum VaultStorageConfig {
    static let githubAssetName = "iPadSync.ipa"
    static let appDisplayTitle = "iPadSync"

    /// Public folders root (`Documents/`), visible in Apple's Files app under On My iPad -> iPadSync.
    static func publicDocumentsRootURL() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        if !FileManager.default.fileExists(atPath: docs.path) {
            try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        }
        return docs
    }

    /// Private Vault folders root (`Library/Application Support/PrivateVault/Folders/`).
    /// Completely invisible to Apple's Photos app, invisible to Apple's Files app, invisible to iTunes File Sharing, and excluded from backups.
    static func privateVaultFoldersRootURL() -> URL {
        let appSupport = (try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]

        var vaultRoot = appSupport
            .appendingPathComponent("PrivateVault", isDirectory: true)
            .appendingPathComponent("Folders", isDirectory: true)

        if !FileManager.default.fileExists(atPath: vaultRoot.path) {
            try? FileManager.default.createDirectory(
                at: vaultRoot,
                withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
            )
        }
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        try? vaultRoot.setResourceValues(rv)
        return vaultRoot
    }

    static func appSupportMetadataDirectoryURL() throws -> URL {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        var dir = base.appendingPathComponent("iPadSync", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        try? dir.setResourceValues(rv)
        return dir
    }

    static func thumbnailCacheDirectoryURL() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        var dir = caches.appendingPathComponent("VaultThumbnails", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        try? dir.setResourceValues(rv)
        return dir
    }
}
