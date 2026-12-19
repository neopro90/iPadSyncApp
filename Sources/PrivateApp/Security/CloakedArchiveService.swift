import Foundation
import CryptoKit

enum EmergencySecurityAction: String, Codable, CaseIterable, Identifiable, Sendable {
    case wipeAll = "wipe_all"
    case encryptAndHide = "encrypt_and_hide"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .wipeAll:
            return "Xoá tất cả (Xoá vĩnh viễn tệp & cấu hình)"
        case .encryptAndHide:
            return "Mã hoá và ẩn (Khôi phục qua ô Tìm kiếm)"
        }
    }
}

struct CloakedArchiveEnvelope: Codable, Sendable {
    let archiveId: UUID
    let targetMode: SyncPrivacyMode
    let kdfSaltBase64: String
    let sealedPayloadBase64: String
}

fileprivate struct CloakedSecretPayload: Codable, Sendable {
    let archiveDataKeyBase64: String
    let pair: SyncPair
    let smbPassword: String
    let manifest: SyncManifest
}

struct MatchedCloakedArchive: Identifiable, Sendable {
    var id: UUID { archiveId }
    let archiveId: UUID
    let archiveDirectoryURL: URL
    let derivedWrappingKeyData: Data
    let kdfSaltBase64: String
    fileprivate let payload: CloakedSecretPayload

    var folderTitle: String { payload.pair.title }
    var localFolderName: String { payload.pair.localFolderName }
}

final class CloakedArchiveService: @unchecked Sendable {
    static let shared = CloakedArchiveService()

    private static let kdfIterations = 25_000
    private static let cloakedMagic: [UInt8] = [0x43, 0x4C, 0x4B, 0x31, 0x45, 0x4E, 0x43, 0x00] // "CLK1ENC\0"
    private static let chunkLimit = 4 * 1024 * 1024
    private static let archiveCipherLock = NSLock()

    private init() {
        migrateLegacyDotDirectoryIfNeeded()
    }

    // MARK: - Pre-computed Folder Wrapping Key Management (Plaintext password is NEVER stored!)

    private static func wrapKeyAccount(for pairId: UUID) -> String {
        "folder_cloak_wrap_key_\(pairId.uuidString)"
    }

    private static func saltAccount(for pairId: UUID) -> String {
        "folder_cloak_kdf_salt_\(pairId.uuidString)"
    }

    func hasConfiguredEncryptionPassword(for pairId: UUID) -> Bool {
        guard let keyData = KeychainHelper.loadData(forKey: Self.wrapKeyAccount(for: pairId)),
              keyData.count == 32 else {
            return false
        }
        return true
    }

    func setFolderEncryptionPassword(_ password: String, for pairId: UUID) {
        let trimmed = password.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        var saltBytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, saltBytes.count, &saltBytes)
        let saltData = Data(saltBytes)
        let derived = Self.deriveSymmetricKeyData(password: trimmed, salt: saltData)

        KeychainHelper.saveData(saltData, forKey: Self.saltAccount(for: pairId))
        KeychainHelper.saveData(derived, forKey: Self.wrapKeyAccount(for: pairId))
    }

    func removeFolderEncryptionKey(for pairId: UUID) {
        KeychainHelper.delete(forKey: Self.wrapKeyAccount(for: pairId))
        KeychainHelper.delete(forKey: Self.saltAccount(for: pairId))
    }

    static func deriveSymmetricKeyData(password: String, salt: Data) -> Data {
        var acc = Data()
        acc.append(salt)
        acc.append(Data(password.utf8))
        var hash = Data(SHA256.hash(data: acc))

        for i in 0..<kdfIterations {
            var roundInput = Data(capacity: hash.count + salt.count + 4)
            roundInput.append(hash)
            roundInput.append(salt)
            var idxLE = UInt32(i).littleEndian
            withUnsafeBytes(of: &idxLE) { roundInput.append(contentsOf: $0) }
            hash = Data(SHA256.hash(data: roundInput))
        }
        return hash
    }

    // MARK: - Hidden Cloaked Storage Directory (Non-dot folder name so iOS NSDirectoryEnumerator never skips children!)

    static func cloakedRootDirectoryURL() -> URL {
        let appSupport = (try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]

        var dir = appSupport.appendingPathComponent("SysCacheBlobs", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
            )
        }
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        try? dir.setResourceValues(rv)
        return dir
    }

    private func migrateLegacyDotDirectoryIfNeeded() {
        guard let appSupport = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ) else { return }
        let legacyDir = appSupport.appendingPathComponent(".sys_cache_blobs", isDirectory: true)
        let fm = FileManager.default
        guard fm.fileExists(atPath: legacyDir.path) else { return }

        let newRoot = Self.cloakedRootDirectoryURL()
        if let children = try? fm.contentsOfDirectory(at: legacyDir, includingPropertiesForKeys: nil) {
            for child in children {
                let dst = newRoot.appendingPathComponent(child.lastPathComponent)
                if !fm.fileExists(atPath: dst.path) {
                    try? fm.moveItem(at: child, to: dst)
                }
            }
        }
        try? fm.removeItem(at: legacyDir)
    }

    /// Returns true when at least one cloaked archive exists for the given mode (used for the subtle faint-blue Search Bar indicator).
    func hasAnyCloakedArchives(inMode mode: SyncPrivacyMode) -> Bool {
        let root = Self.cloakedRootDirectoryURL()
        guard let subdirs = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else {
            return false
        }
        for dir in subdirs {
            let envURL = dir.appendingPathComponent("envelope.json")
            if let data = try? Data(contentsOf: envURL),
               let env = try? JSONDecoder().decode(CloakedArchiveEnvelope.self, from: data),
               env.targetMode == mode {
                return true
            }
        }
        return false
    }

    func wipeAllCloakedArchives() {
        let root = Self.cloakedRootDirectoryURL()
        if FileManager.default.fileExists(atPath: root.path) {
            try? FileManager.default.removeItem(at: root)
        }
    }

    // MARK: - Emergency Cloak & Hide Execution

    func cloakPairImmediately(_ pair: SyncPair) {
        let fm = FileManager.default
        let sourceFolderURL = pair.localFolderURL

        let wrapKeyData: Data
        let saltData: Data
        if let savedKey = KeychainHelper.loadData(forKey: Self.wrapKeyAccount(for: pair.id)),
           savedKey.count == 32,
           let savedSalt = KeychainHelper.loadData(forKey: Self.saltAccount(for: pair.id)) {
            wrapKeyData = savedKey
            saltData = savedSalt
        } else {
            var fallbackSalt = [UInt8](repeating: 0, count: 16)
            _ = SecRandomCopyBytes(kSecRandomDefault, fallbackSalt.count, &fallbackSalt)
            saltData = Data(fallbackSalt)
            wrapKeyData = Self.deriveSymmetricKeyData(password: pair.title, salt: saltData)
        }

        // Destroy the pre-derived wrapping key from Keychain immediately
        removeFolderEncryptionKey(for: pair.id)

        let archiveId = UUID()
        let archiveDir = Self.cloakedRootDirectoryURL().appendingPathComponent(archiveId.uuidString, isDirectory: true)
        let filesDestDir = archiveDir.appendingPathComponent("payload", isDirectory: true)
        try? fm.createDirectory(at: archiveDir, withIntermediateDirectories: true)

        if fm.fileExists(atPath: sourceFolderURL.path) {
            try? fm.moveItem(at: sourceFolderURL, to: filesDestDir)
        } else {
            try? fm.createDirectory(at: filesDestDir, withIntermediateDirectories: true)
        }

        let archiveDataKey = SymmetricKey(size: .bits256)
        let archiveDataKeyRaw = archiveDataKey.withUnsafeBytes { Data($0) }

        let smbPwd = SMBClientService.loadPassword(for: pair.id)
        let manifest = SyncManifest.load(for: pair.id)

        SMBClientService.deletePassword(for: pair.id)
        SyncManifest.delete(for: pair.id)

        let secretPayload = CloakedSecretPayload(
            archiveDataKeyBase64: archiveDataKeyRaw.base64EncodedString(),
            pair: pair,
            smbPassword: smbPwd,
            manifest: manifest
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let secretJSON = try? encoder.encode(secretPayload) else { return }

        let wrappingKey = SymmetricKey(data: wrapKeyData)
        guard let sealed = try? AES.GCM.seal(secretJSON, using: wrappingKey),
              let combined = sealed.combined else {
            return
        }

        let envelope = CloakedArchiveEnvelope(
            archiveId: archiveId,
            targetMode: pair.privacyMode,
            kdfSaltBase64: saltData.base64EncodedString(),
            sealedPayloadBase64: combined.base64EncodedString()
        )

        if let envData = try? JSONEncoder().encode(envelope) {
            let envURL = archiveDir.appendingPathComponent("envelope.json")
            try? envData.write(to: envURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }

        let wasAlreadyVaultEncrypted = (pair.privacyMode == .privateVault)

        Task.detached(priority: .userInitiated) {
            Self.encryptDirectoryWithArchiveKey(
                directoryURL: filesDestDir,
                archiveKey: archiveDataKey,
                unwrapVaultMasterFirst: wasAlreadyVaultEncrypted
            )
        }
    }

    private static func encryptDirectoryWithArchiveKey(
        directoryURL: URL,
        archiveKey: SymmetricKey,
        unwrapVaultMasterFirst: Bool
    ) {
        archiveCipherLock.lock()
        defer { archiveCipherLock.unlock() }

        guard let enumerator = FileManager.default.enumerator(
            at: directoryURL,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: []
        ) else {
            return
        }

        for case let fileURL as URL in enumerator {
            let name = fileURL.lastPathComponent
            if name.hasPrefix(".clk_") || name.hasPrefix(".unclk_") || name.hasPrefix(".ipadsync_") {
                continue
            }
            guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
                  vals.isRegularFile == true else {
                continue
            }
            if unwrapVaultMasterFirst && VaultCryptoService.shared.isEncryptedFile(at: fileURL) {
                try? VaultCryptoService.shared.decryptFileInPlaceIfEncrypted(at: fileURL)
            }
            try? encryptSingleFile(at: fileURL, using: archiveKey, modDate: vals.contentModificationDate)
        }
    }

    // MARK: - Search-Bar Password Probe & Multi-Session Complete Restoration

    /// Finds ALL cloaked archives across ALL past cloaking sessions in `mode` that match `candidatePassword`.
    func findMatchingArchives(forPassword candidatePassword: String, inMode mode: SyncPrivacyMode) -> [MatchedCloakedArchive] {
        let trimmed = candidatePassword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let root = Self.cloakedRootDirectoryURL()
        guard let subdirs = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else {
            return []
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        var derivedCache: [String: Data] = [:]
        var matches: [MatchedCloakedArchive] = []

        for dir in subdirs {
            let envURL = dir.appendingPathComponent("envelope.json")
            guard let envData = try? Data(contentsOf: envURL),
                  let env = try? JSONDecoder().decode(CloakedArchiveEnvelope.self, from: envData),
                  env.targetMode == mode,
                  let saltData = Data(base64Encoded: env.kdfSaltBase64),
                  let sealedBytes = Data(base64Encoded: env.sealedPayloadBase64) else {
                continue
            }

            let derivedData: Data
            if let cached = derivedCache[env.kdfSaltBase64] {
                derivedData = cached
            } else {
                derivedData = Self.deriveSymmetricKeyData(password: trimmed, salt: saltData)
                derivedCache[env.kdfSaltBase64] = derivedData
            }

            let symKey = SymmetricKey(data: derivedData)
            guard let box = try? AES.GCM.SealedBox(combined: sealedBytes),
                  let plainJSON = try? AES.GCM.open(box, using: symKey),
                  let secretPayload = try? decoder.decode(CloakedSecretPayload.self, from: plainJSON) else {
                continue
            }

            matches.append(
                MatchedCloakedArchive(
                    archiveId: env.archiveId,
                    archiveDirectoryURL: dir,
                    derivedWrappingKeyData: derivedData,
                    kdfSaltBase64: env.kdfSaltBase64,
                    payload: secretPayload
                )
            )
        }

        return matches
    }

    /// Restores ALL matched cloaked archives across multiple cloaking runs, merging files & manifests cleanly without losing any files.
    func restoreArchives(_ archives: [MatchedCloakedArchive]) async {
        await Task.detached(priority: .userInitiated) {
            Self.archiveCipherLock.lock()
            Self.archiveCipherLock.unlock()
        }.value

        let fm = FileManager.default

        for match in archives {
            let payload = match.payload
            guard let archiveKeyData = Data(base64Encoded: payload.archiveDataKeyBase64),
                  archiveKeyData.count == 32 else {
                continue
            }
            let archiveKey = SymmetricKey(data: archiveKeyData)
            let payloadFilesDir = match.archiveDirectoryURL.appendingPathComponent("payload", isDirectory: true)

            // 1. Decrypt all files inside payloadFilesDir (and re-encrypt with VaultCryptoService if Private!)
            await Task.detached(priority: .userInitiated) {
                if let enumerator = FileManager.default.enumerator(
                    at: payloadFilesDir,
                    includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
                    options: []
                ) {
                    for case let fileURL as URL in enumerator {
                        let name = fileURL.lastPathComponent
                        if name.hasPrefix(".clk_") || name.hasPrefix(".unclk_") { continue }
                        guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
                              vals.isRegularFile == true else {
                            continue
                        }
                        try? Self.decryptSingleFile(at: fileURL, using: archiveKey, modDate: vals.contentModificationDate)
                        if payload.pair.privacyMode == .privateVault {
                            try? VaultCryptoService.shared.encryptFileInPlace(at: fileURL, preservingModifiedDate: vals.contentModificationDate)
                        }
                    }
                }
            }.value

            // 2. Determine target pair ID (if a pair with the same localFolderName & privacyMode already exists from an earlier restored run, merge into it!)
            let activePairToRestore: SyncPair = await MainActor.run {
                if let existingSameFolder = SyncStore.shared.syncPairs.first(where: {
                    $0.privacyMode == payload.pair.privacyMode &&
                    $0.localFolderName.lowercased() == payload.pair.localFolderName.lowercased()
                }) {
                    return existingSameFolder
                }
                return payload.pair
            }

            let destFolderURL = activePairToRestore.localFolderURL
            let destParent = destFolderURL.deletingLastPathComponent()
            if !fm.fileExists(atPath: destParent.path) {
                try? fm.createDirectory(at: destParent, withIntermediateDirectories: true)
            }

            // 3. Recursive directory merge so multi-run cloaked folders combine 100% of files & subfolders!
            if fm.fileExists(atPath: payloadFilesDir.path) {
                if !fm.fileExists(atPath: destFolderURL.path) {
                    try? fm.moveItem(at: payloadFilesDir, to: destFolderURL)
                } else {
                    Self.mergeDirectoryTreeRecursively(from: payloadFilesDir, into: destFolderURL)
                }
            }

            // 4. Re-arm wrapping key & salt in Keychain for activePairToRestore.id so future emergency cloaks work automatically
            if let saltData = Data(base64Encoded: match.kdfSaltBase64) {
                KeychainHelper.saveData(saltData, forKey: Self.saltAccount(for: activePairToRestore.id))
                KeychainHelper.saveData(match.derivedWrappingKeyData, forKey: Self.wrapKeyAccount(for: activePairToRestore.id))
            }

            // 5. Merge manifest entries & upsert SyncPair in Settings
            var mergedManifest = SyncManifest.load(for: activePairToRestore.id)
            for (k, v) in payload.manifest.entries {
                mergedManifest.entries[k] = v
            }
            mergedManifest.updatedAt = Date()
            try? mergedManifest.save()

            await MainActor.run {
                SyncStore.shared.upsertPair(
                    activePairToRestore,
                    smbPassword: activePairToRestore.provider == .smb ? payload.smbPassword : nil
                )
            }

            // 6. Remove restored archive directory
            try? fm.removeItem(at: match.archiveDirectoryURL)
        }

        await MainActor.run {
            MediaGalleryIndexer.shared.reloadLibrary()
            StorageQuotaManager.shared.refresh()
            NotificationCenter.default.post(name: .iPadSyncDidFinishRun, object: nil)
        }
    }

    private static func mergeDirectoryTreeRecursively(from sourceDir: URL, into targetDir: URL) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: targetDir.path) {
            try? fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
        }
        guard let children = try? fm.contentsOfDirectory(
            at: sourceDir,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: []
        ) else {
            return
        }

        for srcItem in children {
            let dstItem = targetDir.appendingPathComponent(srcItem.lastPathComponent)
            let isDir = (try? srcItem.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false

            if isDir {
                mergeDirectoryTreeRecursively(from: srcItem, into: dstItem)
            } else {
                if !fm.fileExists(atPath: dstItem.path) {
                    try? fm.moveItem(at: srcItem, to: dstItem)
                } else {
                    // Check if sizes differ; if different file with same name across runs, keep both!
                    let srcSize = (try? fm.attributesOfItem(atPath: srcItem.path)[.size] as? NSNumber)?.int64Value ?? 0
                    let dstSize = (try? fm.attributesOfItem(atPath: dstItem.path)[.size] as? NSNumber)?.int64Value ?? 0
                    if srcSize != dstSize {
                        let stem = dstItem.deletingPathExtension().lastPathComponent
                        let ext = dstItem.pathExtension
                        let stamp = Int(Date().timeIntervalSince1970)
                        let altName = ext.isEmpty ? "\(stem)_\(stamp)" : "\(stem)_\(stamp).\(ext)"
                        let altDst = targetDir.appendingPathComponent(altName)
                        try? fm.moveItem(at: srcItem, to: altDst)
                    } else {
                        try? fm.removeItem(at: srcItem)
                    }
                }
            }
        }
    }

    // MARK: - Streaming Chunked File Cipher

    private static func isCloakEncrypted(at url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        guard let head = try? h.read(upToCount: 8), head.count == 8 else { return false }
        return Array(head) == cloakedMagic
    }

    private static func encryptSingleFile(at fileURL: URL, using key: SymmetricKey, modDate: Date?) throws {
        if isCloakEncrypted(at: fileURL) { return }
        let fm = FileManager.default
        let tempURL = fileURL.deletingLastPathComponent().appendingPathComponent(".clk_\(UUID().uuidString).tmp")
        fm.createFile(
            atPath: tempURL.path,
            contents: nil,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )
        defer {
            if fm.fileExists(atPath: tempURL.path) { try? fm.removeItem(at: tempURL) }
        }

        let rh = try FileHandle(forReadingFrom: fileURL)
        defer { try? rh.close() }
        let wh = try FileHandle(forWritingTo: tempURL)
        defer { try? wh.close() }

        try wh.write(contentsOf: Data(cloakedMagic))

        while true {
            guard let chunk = try rh.read(upToCount: chunkLimit), !chunk.isEmpty else { break }
            let sealed = try AES.GCM.seal(chunk, using: key)
            guard let combined = sealed.combined else { throw VaultCryptoError.sealFailure }
            var bigLen = UInt32(combined.count).bigEndian
            var prefix = Data()
            withUnsafeBytes(of: &bigLen) { prefix.append(contentsOf: $0) }
            try wh.write(contentsOf: prefix)
            try wh.write(contentsOf: combined)
        }

        try wh.close()
        try rh.close()
        try fm.removeItem(at: fileURL)
        try fm.moveItem(at: tempURL, to: fileURL)
        if let modDate = modDate {
            try? fm.setAttributes([.modificationDate: modDate], ofItemAtPath: fileURL.path)
        }
    }

    private static func decryptSingleFile(at fileURL: URL, using key: SymmetricKey, modDate: Date?) throws {
        guard isCloakEncrypted(at: fileURL) else { return }
        let fm = FileManager.default
        let tempURL = fileURL.deletingLastPathComponent().appendingPathComponent(".unclk_\(UUID().uuidString).tmp")
        fm.createFile(
            atPath: tempURL.path,
            contents: nil,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )
        defer {
            if fm.fileExists(atPath: tempURL.path) { try? fm.removeItem(at: tempURL) }
        }

        let rh = try FileHandle(forReadingFrom: fileURL)
        defer { try? rh.close() }
        let wh = try FileHandle(forWritingTo: tempURL)
        defer { try? wh.close() }

        guard let head = try rh.read(upToCount: 8), head.count == 8, Array(head) == cloakedMagic else {
            throw VaultCryptoError.corruptedHeader
        }

        while true {
            guard let lenBytes = try rh.read(upToCount: 4), !lenBytes.isEmpty else { break }
            guard lenBytes.count == 4 else { throw VaultCryptoError.corruptedChunk }
            var rawLen: UInt32 = 0
            _ = withUnsafeMutableBytes(of: &rawLen) { lenBytes.copyBytes(to: $0) }
            let cLen = Int(UInt32(bigEndian: rawLen))
            guard cLen > 28,
                  let combined = try rh.read(upToCount: cLen),
                  combined.count == cLen else {
                throw VaultCryptoError.corruptedChunk
            }
            let box = try AES.GCM.SealedBox(combined: combined)
            let plain = try AES.GCM.open(box, using: key)
            try wh.write(contentsOf: plain)
        }

        try wh.close()
        try rh.close()
        try fm.removeItem(at: fileURL)
        try fm.moveItem(at: tempURL, to: fileURL)
        if let modDate = modDate {
            try? fm.setAttributes([.modificationDate: modDate], ofItemAtPath: fileURL.path)
        }
    }
}
