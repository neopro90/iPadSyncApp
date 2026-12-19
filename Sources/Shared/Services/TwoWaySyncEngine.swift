import Foundation
import UIKit
import CryptoKit

extension Notification.Name {
    static let iPadSyncDidFinishRun = Notification.Name("iPadSyncDidFinishRun")
}

struct LocalFileEntry: Sendable {
    let name: String
    let relativePath: String
    let url: URL
    let size: Int64
    let modifiedDate: Date
}

struct TabSyncRuntimeState: Equatable, Sendable {
    var isSyncing: Bool = false
    var activePairId: UUID? = nil
    var statusMessage: String = "Sẵn sàng đồng bộ"
    var completedSteps: Int = 0
    var totalSteps: Int = 0
}

@MainActor
final class SyncStore: ObservableObject {
    static let shared = SyncStore()

    private static let autoSyncKey = "ipadsync_auto_sync_on_launch"

    @Published var syncPairs: [SyncPair] = []
    @Published var syncLogs: [SyncRunRecord] = []

    @Published private(set) var publicSyncState = TabSyncRuntimeState()
    @Published private(set) var privateSyncState = TabSyncRuntimeState()

    @Published var autoSyncOnLaunch: Bool {
        didSet {
            UserDefaults.standard.set(autoSyncOnLaunch, forKey: Self.autoSyncKey)
        }
    }

    private var publicActiveTask: Task<Void, Never>? = nil
    private var privateActiveTask: Task<Void, Never>? = nil

    private init() {
        self.autoSyncOnLaunch = UserDefaults.standard.bool(forKey: Self.autoSyncKey)
        Self.ensureStorageDirectoriesReady()
        loadPairs()
        migratePairFoldersIfNeeded()
        loadLogs()
        scheduleStartupDuplicateSweep()
    }

    /// Automatically sweeps and cleans up any duplicate files across Public and Private libraries on launch
    /// (including duplicates left behind when an old config was deleted while keeping files and a new config was created).
    private func scheduleStartupDuplicateSweep() {
        let pubActive = Set(
            syncPairs
                .filter { $0.privacyMode == .publicFolder }
                .map { SyncPair.sanitizeFolderName($0.localFolderName).lowercased() }
        )
        let privActive = Set(
            syncPairs
                .filter { $0.privacyMode == .privateVault }
                .map { SyncPair.sanitizeFolderName($0.localFolderName).lowercased() }
        )
        Task.detached(priority: .utility) {
            let cleanedPub = Self.deduplicateLibraryFiles(
                targetPairFolder: nil,
                isPrivateVault: false,
                activePairFolderNamesLower: pubActive
            )
            let cleanedPriv = Self.deduplicateLibraryFiles(
                targetPairFolder: nil,
                isPrivateVault: true,
                activePairFolderNamesLower: privActive
            )
            if cleanedPub > 0 || cleanedPriv > 0 {
                await MainActor.run {
                    StorageQuotaManager.shared.refresh()
                    NotificationCenter.default.post(name: .iPadSyncDidFinishRun, object: nil)
                }
            }
        }
    }

    func syncState(for mode: SyncPrivacyMode) -> TabSyncRuntimeState {
        mode == .privateVault ? privateSyncState : publicSyncState
    }

    func isSyncing(for mode: SyncPrivacyMode) -> Bool {
        syncState(for: mode).isSyncing
    }

    private func mutateSyncState(for mode: SyncPrivacyMode, _ body: (inout TabSyncRuntimeState) -> Void) {
        switch mode {
        case .publicFolder:
            body(&publicSyncState)
        case .privateVault:
            body(&privateSyncState)
        }
        UIApplication.shared.isIdleTimerDisabled = (publicSyncState.isSyncing || privateSyncState.isSyncing)
    }

    private func setActiveTask(_ task: Task<Void, Never>?, for mode: SyncPrivacyMode) {
        switch mode {
        case .publicFolder:
            publicActiveTask = task
        case .privateVault:
            privateActiveTask = task
        }
    }

    // MARK: - Persistence

    private static func appSupportDir() throws -> URL {
        try VaultStorageConfig.appSupportMetadataDirectoryURL()
    }

    static func ensureStorageDirectoriesReady() {
        _ = VaultStorageConfig.publicDocumentsRootURL()
        _ = VaultStorageConfig.privateVaultFoldersRootURL()
        // Remove legacy v1.0 helper txt if no public folders exist to keep Files clean
        let legacyTxt = VaultStorageConfig.publicDocumentsRootURL().appendingPathComponent("HUONG_DAN_IPADSYNC.txt")
        if FileManager.default.fileExists(atPath: legacyTxt.path) {
            try? FileManager.default.removeItem(at: legacyTxt)
        }
    }

    private func migratePairFoldersIfNeeded() {
        for pair in syncPairs {
            Self.migrateFolderIfNeeded(for: pair)
        }
    }

    private static func migrateFolderIfNeeded(for pair: SyncPair) {
        let targetDir = pair.localFolderURL
        let altDir = pair.alternateStorageFolderURL
        let fm = FileManager.default

        if fm.fileExists(atPath: altDir.path) {
            if !fm.fileExists(atPath: targetDir.path) {
                try? fm.moveItem(at: altDir, to: targetDir)
            } else {
                // Merge contents from altDir into targetDir
                if let children = try? fm.contentsOfDirectory(atPath: altDir.path) {
                    for child in children {
                        let src = altDir.appendingPathComponent(child)
                        let dst = targetDir.appendingPathComponent(child)
                        if !fm.fileExists(atPath: dst.path) {
                            try? fm.moveItem(at: src, to: dst)
                        }
                    }
                }
                try? fm.removeItem(at: altDir)
            }
        }
        if !fm.fileExists(atPath: targetDir.path) {
            try? fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
        }

        // Ensure encryption/decryption matches the pair's privacyMode
        let isPrivate = (pair.privacyMode == .privateVault)
        Task.detached(priority: .utility) {
            if isPrivate {
                VaultCryptoService.shared.encryptAllUnencryptedFilesInPrivateVault()
            } else {
                VaultCryptoService.shared.decryptAllFilesInDirectory(targetDir)
            }
            await MainActor.run {
                NotificationCenter.default.post(name: .iPadSyncDidFinishRun, object: nil)
            }
        }
    }

    func loadPairs() {
        guard let url = try? Self.appSupportDir().appendingPathComponent("sync_pairs.json"),
              let data = try? Data(contentsOf: url) else {
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([SyncPair].self, from: data) {
            var upgraded = false
            self.syncPairs = decoded.map { pair in
                var p = pair
                if p.provider == .smb, let smb = p.smbConfig, !smb.remoteSubpath.isEmpty {
                    let trimmed = p.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    let shareOnly = smb.shareName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.caseInsensitiveCompare(shareOnly) == .orderedSame ||
                        trimmed.caseInsensitiveCompare("SMB \(shareOnly)") == .orderedSame ||
                        trimmed.caseInsensitiveCompare("SMB_\(shareOnly)") == .orderedSame {
                        p.title = "SMB \(smb.shortTargetPath)"
                        upgraded = true
                    }
                }
                return p
            }
            if upgraded {
                savePairs()
            }
        }
    }

    func savePairs() {
        guard let url = try? Self.appSupportDir().appendingPathComponent("sync_pairs.json") else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(syncPairs) {
            try? data.write(to: url, options: .atomic)
        }
    }

    func loadLogs() {
        guard let url = try? Self.appSupportDir().appendingPathComponent("sync_logs.json"),
              let data = try? Data(contentsOf: url) else {
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([SyncRunRecord].self, from: data) {
            self.syncLogs = decoded
        }
    }

    func saveLogs() {
        guard let url = try? Self.appSupportDir().appendingPathComponent("sync_logs.json") else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let trimmed = Array(syncLogs.prefix(50))
        if let data = try? encoder.encode(trimmed) {
            try? data.write(to: url, options: .atomic)
        }
    }

    func isPrivateLog(_ record: SyncRunRecord) -> Bool {
        if let explicitMode = record.privacyMode {
            return explicitMode == .privateVault
        }
        if let matchedPair = syncPairs.first(where: { $0.id == record.pairId }) {
            return matchedPair.privacyMode == .privateVault
        }
        return false
    }

    func clearLogs(for mode: SyncPrivacyMode) {
        switch mode {
        case .publicFolder:
            syncLogs.removeAll { !isPrivateLog($0) }
        case .privateVault:
            syncLogs.removeAll { isPrivateLog($0) }
        }
        saveLogs()
    }

    // MARK: - CRUD

    func upsertPair(_ pair: SyncPair, smbPassword: String? = nil, folderEncryptionPassword: String? = nil) {
        if let smbPassword = smbPassword, pair.provider == .smb {
            SMBClientService.savePassword(smbPassword, for: pair.id)
        }
        if let encPwd = folderEncryptionPassword,
           !encPwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            CloakedArchiveService.shared.setFolderEncryptionPassword(encPwd, for: pair.id)
        }

        if let idx = syncPairs.firstIndex(where: { $0.id == pair.id }) {
            let previousPair = syncPairs[idx]
            let prevPath = previousPair.localFolderURL.resolvingSymlinksInPath().standardizedFileURL.path
            let newPath = pair.localFolderURL.resolvingSymlinksInPath().standardizedFileURL.path
            if prevPath != newPath && FileManager.default.fileExists(atPath: previousPair.localFolderURL.path) {
                let fm = FileManager.default
                if !fm.fileExists(atPath: pair.localFolderURL.path) {
                    try? fm.moveItem(at: previousPair.localFolderURL, to: pair.localFolderURL)
                } else {
                    if let items = try? fm.contentsOfDirectory(atPath: previousPair.localFolderURL.path) {
                        for child in items {
                            let src = previousPair.localFolderURL.appendingPathComponent(child)
                            let dst = pair.localFolderURL.appendingPathComponent(child)
                            if !fm.fileExists(atPath: dst.path) {
                                try? fm.moveItem(at: src, to: dst)
                            }
                        }
                    }
                    try? fm.removeItem(at: previousPair.localFolderURL)
                }
            }
            Self.migrateFolderIfNeeded(for: pair)
            syncPairs[idx] = pair
        } else {
            Self.migrateFolderIfNeeded(for: pair)
            syncPairs.append(pair)
        }
        savePairs()
        NotificationCenter.default.post(name: .iPadSyncDidFinishRun, object: nil)
    }

    func deletePair(_ pair: SyncPair, removeLocalFiles: Bool = false) {
        syncPairs.removeAll { $0.id == pair.id }
        SMBClientService.deletePassword(for: pair.id)
        CloakedArchiveService.shared.removeFolderEncryptionKey(for: pair.id)
        SyncManifest.delete(for: pair.id)
        if removeLocalFiles {
            if FileManager.default.fileExists(atPath: pair.localFolderURL.path) {
                try? FileManager.default.removeItem(at: pair.localFolderURL)
            }
            if FileManager.default.fileExists(atPath: pair.alternateStorageFolderURL.path) {
                try? FileManager.default.removeItem(at: pair.alternateStorageFolderURL)
            }
        }
        savePairs()
        StorageQuotaManager.shared.refresh()
        NotificationCenter.default.post(name: .iPadSyncDidFinishRun, object: nil)
    }

    /// Executes the user-selected emergency action (Wipe All vs Encrypt & Hide) on repeated taps of a tab.
    func executeTabEmergencyTrigger(for mode: SyncPrivacyMode) {
        switch PasscodeLockManager.shared.tabEmergencyAction {
        case .wipeAll:
            emergencyPanicWipe(for: mode)
        case .encryptAndHide:
            cloakAndHideLibrary(for: mode)
        }
    }

    func cloakAndHideAllLibraries() {
        cloakAndHideLibrary(for: .publicFolder)
        cloakAndHideLibrary(for: .privateVault)
    }

    func cloakAndHideLibrary(for mode: SyncPrivacyMode) {
        cancelActiveSync(for: mode)

        let matchingPairs = syncPairs.filter { $0.privacyMode == mode }
        let matchingIds = Set(matchingPairs.map(\.id))

        for pair in matchingPairs {
            CloakedArchiveService.shared.cloakPairImmediately(pair)
        }

        syncPairs.removeAll { $0.privacyMode == mode }
        savePairs()

        syncLogs.removeAll { matchingIds.contains($0.pairId) }
        saveLogs()

        let fm = FileManager.default
        switch mode {
        case .publicFolder:
            let pubRoot = VaultStorageConfig.publicDocumentsRootURL()
            if let leftovers = try? fm.contentsOfDirectory(at: pubRoot, includingPropertiesForKeys: nil) {
                for url in leftovers { try? fm.removeItem(at: url) }
            }
            let thumbDir = VaultStorageConfig.thumbnailCacheDirectoryURL()
            if fm.fileExists(atPath: thumbDir.path) {
                try? fm.removeItem(at: thumbDir)
            }
            _ = VaultStorageConfig.thumbnailCacheDirectoryURL()
            Task { await VaultThumbnailCache.shared.purgePublicMemoryCache() }

        case .privateVault:
            let privRoot = VaultStorageConfig.privateVaultFoldersRootURL()
            if let leftovers = try? fm.contentsOfDirectory(at: privRoot, includingPropertiesForKeys: nil) {
                for url in leftovers { try? fm.removeItem(at: url) }
            }
            VaultCryptoService.shared.purgeEphemeralDecryptedFiles()
            PasscodeLockManager.shared.lockPrivateLibrary()
        }

        MediaGalleryIndexer.shared.clearImmediatelyAndReload(mode: mode)
        StorageQuotaManager.shared.refresh()
        NotificationCenter.default.post(name: .iPadSyncDidFinishRun, object: nil)
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }

    /// Emergency panic wipe: Instantly destroys all local files of the target library AND removes all matching sync paths/credentials from Settings without confirmation.
    func emergencyPanicWipe(for mode: SyncPrivacyMode) {
        cancelActiveSync(for: mode)

        let matchingPairs = syncPairs.filter { $0.privacyMode == mode }
        let matchingIds = Set(matchingPairs.map(\.id))

        for pair in matchingPairs {
            SMBClientService.deletePassword(for: pair.id)
            CloakedArchiveService.shared.removeFolderEncryptionKey(for: pair.id)
            SyncManifest.delete(for: pair.id)
        }

        syncPairs.removeAll { $0.privacyMode == mode }
        savePairs()

        syncLogs.removeAll { matchingIds.contains($0.pairId) }
        saveLogs()

        let fm = FileManager.default
        switch mode {
        case .publicFolder:
            let pubRoot = VaultStorageConfig.publicDocumentsRootURL()
            if let children = try? fm.contentsOfDirectory(at: pubRoot, includingPropertiesForKeys: nil) {
                for url in children {
                    try? fm.removeItem(at: url)
                }
            }
            let thumbDir = VaultStorageConfig.thumbnailCacheDirectoryURL()
            if fm.fileExists(atPath: thumbDir.path) {
                try? fm.removeItem(at: thumbDir)
            }
            _ = VaultStorageConfig.thumbnailCacheDirectoryURL()
            Task {
                await VaultThumbnailCache.shared.purgePublicMemoryCache()
            }

        case .privateVault:
            let privRoot = VaultStorageConfig.privateVaultFoldersRootURL()
            if fm.fileExists(atPath: privRoot.path) {
                try? fm.removeItem(at: privRoot)
            }
            _ = VaultStorageConfig.privateVaultFoldersRootURL()
            VaultCryptoService.shared.purgeEphemeralDecryptedFiles()
            PasscodeLockManager.shared.lockPrivateLibrary()
        }

        MediaGalleryIndexer.shared.clearImmediatelyAndReload(mode: mode)
        StorageQuotaManager.shared.refresh()
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.warning)
    }

    func resetAllDataToFactoryInstall() {
        publicActiveTask?.cancel()
        privateActiveTask?.cancel()
        publicActiveTask = nil
        privateActiveTask = nil
        syncPairs.removeAll()
        syncLogs.removeAll()
        autoSyncOnLaunch = false
        publicSyncState = TabSyncRuntimeState()
        privateSyncState = TabSyncRuntimeState()
        UIApplication.shared.isIdleTimerDisabled = false

        let fm = FileManager.default
        // Wipe Public Documents
        let pubRoot = VaultStorageConfig.publicDocumentsRootURL()
        if let children = try? fm.contentsOfDirectory(at: pubRoot, includingPropertiesForKeys: nil) {
            for url in children { try? fm.removeItem(at: url) }
        }
        // Wipe Private Encrypted Vault
        let privRoot = VaultStorageConfig.privateVaultFoldersRootURL()
        let privContainer = privRoot.deletingLastPathComponent()
        if fm.fileExists(atPath: privContainer.path) {
            try? fm.removeItem(at: privContainer)
        }
        // Wipe Thumbnail Cache
        let thumbDir = VaultStorageConfig.thumbnailCacheDirectoryURL()
        if fm.fileExists(atPath: thumbDir.path) {
            try? fm.removeItem(at: thumbDir)
        }
        // Wipe Application Support metadata (sync_pairs.json, sync_logs.json, manifests, favorites)
        if let metaDir = try? VaultStorageConfig.appSupportMetadataDirectoryURL(),
           fm.fileExists(atPath: metaDir.path) {
            try? fm.removeItem(at: metaDir)
        }
        // Recreate clean empty directories
        _ = VaultStorageConfig.publicDocumentsRootURL()
        _ = VaultStorageConfig.privateVaultFoldersRootURL()
        _ = VaultStorageConfig.thumbnailCacheDirectoryURL()
        _ = try? VaultStorageConfig.appSupportMetadataDirectoryURL()
    }

    // MARK: - Independent Parallel Sync Execution Per Tab

    func cancelActiveSync(for mode: SyncPrivacyMode) {
        switch mode {
        case .publicFolder:
            publicActiveTask?.cancel()
        case .privateVault:
            privateActiveTask?.cancel()
        }
        mutateSyncState(for: mode) { $0.statusMessage = "Đang huỷ đồng bộ..." }
    }

    func syncAllEnabled() {
        syncEnabled(for: .publicFolder)
        syncEnabled(for: .privateVault)
    }

    func syncEnabled(for mode: SyncPrivacyMode) {
        guard !isSyncing(for: mode) else { return }
        let targets = syncPairs.filter { $0.isEnabled && $0.privacyMode == mode }
        guard !targets.isEmpty else { return }
        runSyncQueue(pairs: targets, mode: mode)
    }

    func syncSingle(_ pair: SyncPair) {
        let mode = pair.privacyMode
        guard !isSyncing(for: mode) else { return }
        runSyncQueue(pairs: [pair], mode: mode)
    }

    #if !PRIVATE_VAULT_APP
    func importExistingLocalFilesToPhotos(_ pair: SyncPair) {
        let mode = pair.privacyMode
        guard !isSyncing(for: mode) else { return }
        mutateSyncState(for: mode) {
            $0.isSyncing = true
            $0.activePairId = pair.id
            $0.completedSteps = 0
            $0.totalSteps = 0
            $0.statusMessage = "Đang kiểm tra quyền truy cập ứng dụng Ảnh..."
        }

        let task = Task {
            defer {
                self.mutateSyncState(for: mode) {
                    $0.isSyncing = false
                    $0.activePairId = nil
                }
                self.setActiveTask(nil, for: mode)
                StorageQuotaManager.shared.refresh()
                NotificationCenter.default.post(name: .iPadSyncDidFinishRun, object: nil)
            }

            let auth = await PhotoLibraryImporter.ensureReadWriteAccess()
            guard auth == .authorized || auth == .limited else {
                let errMsg = PhotoImportError.permissionDenied.localizedDescription
                let rec = SyncRunRecord(
                    id: UUID(),
                    pairId: pair.id,
                    pairTitle: pair.displayScanTarget,
                    provider: pair.provider,
                    privacyMode: pair.privacyMode,
                    startedAt: Date(),
                    finishedAt: Date(),
                    downloadedCount: 0,
                    uploadedCount: 0,
                    deletedCount: 0,
                    errorCount: 1,
                    bytesDownloaded: 0,
                    bytesUploaded: 0,
                    succeeded: false,
                    summaryMessage: errMsg,
                    events: [SyncFileEvent(relativePath: pair.title, action: .error, detail: errMsg)]
                )
                self.syncLogs.insert(rec, at: 0)
                self.saveLogs()
                if let idx = self.syncPairs.firstIndex(where: { $0.id == pair.id }) {
                    self.syncPairs[idx].lastSyncDate = rec.finishedAt
                    self.syncPairs[idx].lastSyncSucceeded = false
                    self.syncPairs[idx].lastSyncSummary = errMsg
                    self.savePairs()
                }
                return
            }

            let startedAt = Date()
            let localMap = Self.scanLocalDirectory(
                rootURL: pair.localFolderURL,
                isPrivateVault: pair.privacyMode == .privateVault,
                ignoreSystemJunk: pair.ignoreSystemJunk
            )
            let mediaEntries = localMap.values
                .filter { PhotoLibraryImporter.isSupportedMedia(pathOrName: $0.name) }
                .sorted { $0.relativePath < $1.relativePath }

            var manifest = SyncManifest.load(for: pair.id)
            let pending = mediaEntries.filter { entry in
                let existingAssetId = manifest.entries[entry.relativePath]?.photoAssetId
                return !PhotoLibraryImporter.assetExists(localIdentifier: existingAssetId)
            }

            self.mutateSyncState(for: mode) {
                $0.totalSteps = pending.count
                $0.completedSteps = 0
            }

            var importedCount = 0
            var errorCount = 0
            var events: [SyncFileEvent] = []

            for item in pending {
                if Task.isCancelled { break }
                self.mutateSyncState(for: mode) {
                    $0.statusMessage = "Đang lưu vào Ảnh: \(item.name)"
                }
                let albumName = PhotoLibraryImporter.albumTitle(for: item.relativePath, fallbackPairTitle: pair.title)
                do {
                    let assetId = try await PhotoLibraryImporter.shared.importMedia(at: item.url, albumTitle: albumName)
                    var entry = manifest.entries[item.relativePath] ?? ManifestEntry(
                        relativePath: item.relativePath,
                        size: item.size,
                        localModified: item.modifiedDate,
                        remoteModified: item.modifiedDate
                    )
                    entry.photoAssetId = assetId
                    if pair.removeLocalCopyAfterPhotosImport {
                        try? FileManager.default.removeItem(at: item.url)
                        entry.offloadedToPhotos = true
                    }
                    manifest.entries[item.relativePath] = entry
                    importedCount += 1
                    events.append(
                        SyncFileEvent(
                            relativePath: item.relativePath,
                            action: .importedToPhotos,
                            bytesTransferred: item.size,
                            detail: "Album: \(albumName)"
                        )
                    )
                } catch {
                    errorCount += 1
                    events.append(
                        SyncFileEvent(
                            relativePath: item.relativePath,
                            action: .error,
                            detail: error.localizedDescription
                        )
                    )
                }
                self.mutateSyncState(for: mode) { $0.completedSteps += 1 }
            }

            manifest.updatedAt = Date()
            try? manifest.save()

            let summary = pending.isEmpty
                ? "Tất cả \(mediaEntries.count) ảnh/video đều đã có trong ứng dụng Ảnh."
                : "Đã lưu \(importedCount) ảnh/video vào ứng dụng Ảnh" + (errorCount > 0 ? " • Lỗi \(errorCount)" : "")

            let rec = SyncRunRecord(
                id: UUID(),
                pairId: pair.id,
                pairTitle: pair.displayScanTarget,
                provider: pair.provider,
                privacyMode: pair.privacyMode,
                startedAt: startedAt,
                finishedAt: Date(),
                downloadedCount: importedCount,
                uploadedCount: 0,
                deletedCount: 0,
                errorCount: errorCount,
                bytesDownloaded: 0,
                bytesUploaded: 0,
                succeeded: errorCount == 0,
                summaryMessage: summary,
                events: events
            )
            self.syncLogs.insert(rec, at: 0)
            self.saveLogs()
            if let idx = self.syncPairs.firstIndex(where: { $0.id == pair.id }) {
                self.syncPairs[idx].lastSyncDate = rec.finishedAt
                self.syncPairs[idx].lastSyncSucceeded = rec.succeeded
                self.syncPairs[idx].lastSyncSummary = rec.summaryMessage
                self.savePairs()
            }
            self.mutateSyncState(for: mode) { $0.statusMessage = summary }
        }
        setActiveTask(task, for: mode)
    }
    #endif

    private func runSyncQueue(pairs: [SyncPair], mode: SyncPrivacyMode) {
        mutateSyncState(for: mode) {
            $0.isSyncing = true
            $0.completedSteps = 0
            $0.totalSteps = 0
        }
        let reserveBytes = StorageQuotaManager.shared.minimumFreeReserveBytes

        let task = Task {
            defer {
                self.mutateSyncState(for: mode) {
                    $0.isSyncing = false
                    $0.activePairId = nil
                }
                self.setActiveTask(nil, for: mode)
                StorageQuotaManager.shared.refresh()
                NotificationCenter.default.post(name: .iPadSyncDidFinishRun, object: nil)
            }

            for pair in pairs {
                if Task.isCancelled { break }
                self.mutateSyncState(for: mode) {
                    $0.activePairId = pair.id
                    $0.completedSteps = 0
                    $0.totalSteps = 0
                    $0.statusMessage = "Đang quét \(pair.displayScanTarget)..."
                }

                let record = await executeSync(for: pair, reserveBytes: reserveBytes)
                self.syncLogs.insert(record, at: 0)
                if self.syncLogs.count > 50 {
                    self.syncLogs = Array(self.syncLogs.prefix(50))
                }
                self.saveLogs()

                if let idx = self.syncPairs.firstIndex(where: { $0.id == pair.id }) {
                    self.syncPairs[idx].lastSyncDate = record.finishedAt
                    self.syncPairs[idx].lastSyncSucceeded = record.succeeded
                    self.syncPairs[idx].lastSyncSummary = record.summaryMessage
                    self.savePairs()
                }
                NotificationCenter.default.post(name: .iPadSyncDidFinishRun, object: nil)
            }

            let doneText = Task.isCancelled ? "Đã huỷ đồng bộ" : "Hoàn tất đồng bộ"
            self.mutateSyncState(for: mode) { $0.statusMessage = doneText }
        }
        setActiveTask(task, for: mode)
    }

    // MARK: - Core Two-Way Sync Algorithm

    private enum PlannedOperation {
        case download(RemoteItem)
        case upload(LocalFileEntry, existingRemote: RemoteItem?)
        case importExistingToPhotos(LocalFileEntry, RemoteItem)
        case conflictKeepBoth(LocalFileEntry, RemoteItem)
        case deleteLocal(LocalFileEntry)
        case deleteRemote(RemoteItem)
    }

    private static func isSameModifiedTime(_ a: Date, _ b: Date) -> Bool {
        abs(a.timeIntervalSince(b)) <= 3.5
    }

    private func executeSync(for pair: SyncPair, reserveBytes: Int64) async -> SyncRunRecord {
        let startedAt = Date()
        var events: [SyncFileEvent] = []
        var downloadedCount = 0
        var uploadedCount = 0
        var photosImportedCount = 0
        var deletedCount = 0
        var errorCount = 0
        var bytesDownloaded: Int64 = 0
        var bytesUploaded: Int64 = 0

        let localRoot = pair.localFolderURL
        if !FileManager.default.fileExists(atPath: localRoot.path) {
            try? FileManager.default.createDirectory(at: localRoot, withIntermediateDirectories: true)
        }

        // Open provider session
        var smbSession: SMBConnectedSession? = nil
        var driveSession: GoogleDriveSession? = nil

        do {
            switch pair.provider {
            case .smb:
                guard let cfg = pair.smbConfig else {
                    throw SMBServiceError.invalidServerURL
                }
                let pwd = SMBClientService.loadPassword(for: pair.id)
                let s = try SMBConnectedSession(config: cfg, password: pwd)
                try await s.connect()
                smbSession = s
            case .googleDrive:
                let folderId = pair.driveConfig?.folderId ?? "root"
                let selectedSubs = pair.driveConfig?.selectedSubfolders ?? []
                driveSession = GoogleDriveSession(rootFolderId: folderId, selectedSubfolders: selectedSubs)
            }
        } catch {
            let msg = error.localizedDescription
            events.append(SyncFileEvent(relativePath: pair.title, action: .error, detail: msg))
            return SyncRunRecord(
                id: UUID(),
                pairId: pair.id,
                pairTitle: pair.displayScanTarget,
                provider: pair.provider,
                privacyMode: pair.privacyMode,
                startedAt: startedAt,
                finishedAt: Date(),
                downloadedCount: 0,
                uploadedCount: 0,
                deletedCount: 0,
                errorCount: 1,
                bytesDownloaded: 0,
                bytesUploaded: 0,
                succeeded: false,
                summaryMessage: msg,
                events: events
            )
        }

        defer {
            if let s = smbSession {
                Task { await s.disconnect() }
            }
        }

        // Scan Local & Remote trees
        let localMap = Self.scanLocalDirectory(
            rootURL: localRoot,
            isPrivateVault: pair.privacyMode == .privateVault,
            ignoreSystemJunk: pair.ignoreSystemJunk,
            allowedTopSubfolders: pair.allowedTopLevelSubfolders
        )
        let remoteMap: [String: RemoteItem]
        do {
            if let s = smbSession {
                remoteMap = try await s.scanRemoteTree(ignoreSystemJunk: pair.ignoreSystemJunk)
            } else if let g = driveSession {
                remoteMap = try await g.scanRemoteTree(ignoreSystemJunk: pair.ignoreSystemJunk)
            } else {
                remoteMap = [:]
            }
        } catch {
            let msg = "Lỗi quét thư mục nguồn: \(error.localizedDescription)"
            events.append(SyncFileEvent(relativePath: pair.remoteDescription, action: .error, detail: msg))
            return SyncRunRecord(
                id: UUID(),
                pairId: pair.id,
                pairTitle: pair.displayScanTarget,
                provider: pair.provider,
                privacyMode: pair.privacyMode,
                startedAt: startedAt,
                finishedAt: Date(),
                downloadedCount: 0,
                uploadedCount: 0,
                deletedCount: 0,
                errorCount: 1,
                bytesDownloaded: 0,
                bytesUploaded: 0,
                succeeded: false,
                summaryMessage: msg,
                events: events
            )
        }

        var manifest = SyncManifest.load(for: pair.id)
        // Normalize all manifest keys to Unicode NFC so APFS NFD vs SMB/Drive NFC never mismatches
        var normalizedManifestEntries: [String: ManifestEntry] = [:]
        for (rawKey, var entry) in manifest.entries {
            let normKey = RemoteItem.normalizeRelativePath(rawKey)
            entry.relativePath = normKey
            normalizedManifestEntries[normKey] = entry
        }
        manifest.entries = normalizedManifestEntries

        if let allowedTop = pair.allowedTopLevelSubfolders {
            // Prune manifest entries belonging to deselected sibling folders so they are ignored instead of treated as deleted!
            manifest.entries = manifest.entries.filter { relKey, _ in
                guard let firstSeg = relKey.split(separator: "/").first.map(String.init) else { return false }
                return allowedTop.contains(firstSeg)
            }
        }

        // 1. Adopt matching files from any deleted config's orphan folders in the same tab BEFORE planning downloads!
        // When user deletes an old config ("keep downloaded files") and creates/edits a new config for the same remote folder,
        // existing files are moved instantaneously into `localRoot` without re-downloading or creating a 2nd duplicate copy!
        let activeFolderNamesInMode = Set(
            self.syncPairs
                .filter { $0.privacyMode == pair.privacyMode }
                .map { SyncPair.sanitizeFolderName($0.localFolderName).lowercased() }
        )
        let remoteItemsSnapshot = Array(remoteMap.values)
        let (adoptedFromOrphans, preCleanedDuplicates) = await Task.detached(priority: .userInitiated) {
            let adopted = Self.adoptMatchingOrphanFiles(
                intoPairFolder: localRoot,
                remoteItems: remoteItemsSnapshot,
                isPrivateVault: pair.privacyMode == .privateVault,
                activePairFolderNamesLower: activeFolderNamesInMode
            )
            let cleaned = Self.deduplicateLibraryFiles(
                targetPairFolder: localRoot,
                isPrivateVault: pair.privacyMode == .privateVault,
                activePairFolderNamesLower: activeFolderNamesInMode
            )
            return (adopted, cleaned)
        }.value

        // Refresh localMap after orphan adoption / pre-clean
        let effectiveLocalMap: [String: LocalFileEntry]
        if adoptedFromOrphans > 0 || preCleanedDuplicates > 0 {
            effectiveLocalMap = Self.scanLocalDirectory(
                rootURL: localRoot,
                isPrivateVault: pair.privacyMode == .privateVault,
                ignoreSystemJunk: pair.ignoreSystemJunk,
                allowedTopSubfolders: pair.allowedTopLevelSubfolders
            )
        } else {
            effectiveLocalMap = localMap
        }

        // Index ALL existing files across the ENTIRE active tab library (including sibling sync configs & remaining orphan files)
        // so we never download a 2nd duplicate copy into the same Album!
        let libraryWideIndex = Self.scanEntireLibraryIndex(
            isPrivateVault: pair.privacyMode == .privateVault,
            excludingPairRoot: localRoot
        )

        // Build canonical (NFC + case-insensitive) lookup tables so casing/Unicode form differences never re-download or duplicate!
        var localByCanonical: [String: LocalFileEntry] = [:]
        for (_, locEntry) in effectiveLocalMap {
            localByCanonical[RemoteItem.canonicalLookupKey(locEntry.relativePath)] = locEntry
        }
        var remoteByCanonical: [String: RemoteItem] = [:]
        var seenRemoteMd5Size: Set<String> = []
        for (_, remEntry) in remoteMap.sorted(by: { $0.key < $1.key }) {
            // If remote source itself has multiple files with identical MD5 + byte size, skip duplicate remote copies right away
            if let md5 = remEntry.md5Checksum, !md5.isEmpty, remEntry.size > 0 {
                let sig = "\(md5.lowercased())|\(remEntry.size)"
                if seenRemoteMd5Size.contains(sig) {
                    continue
                }
                seenRemoteMd5Size.insert(sig)
            }
            remoteByCanonical[RemoteItem.canonicalLookupKey(remEntry.relativePath)] = remEntry
        }
        var manifestByCanonical: [String: ManifestEntry] = [:]
        for (_, mEntry) in manifest.entries {
            manifestByCanonical[RemoteItem.canonicalLookupKey(mEntry.relativePath)] = mEntry
        }

        var allCanonicalKeys = Set(localByCanonical.keys)
        allCanonicalKeys.formUnion(remoteByCanonical.keys)
        allCanonicalKeys.formUnion(manifestByCanonical.keys)
        let sortedCanonicalKeys = allCanonicalKeys.sorted()

        var plan: [PlannedOperation] = []

        for canonKey in sortedCanonicalKeys {
            let local = localByCanonical[canonKey]
            let remote = remoteByCanonical[canonKey]
            let base = manifestByCanonical[canonKey]
            let relPath = remote?.relativePath ?? local?.relativePath ?? base?.relativePath ?? canonKey

            switch (local, remote) {
            case (.some(let loc), .some(let rem)):
                let remDate = rem.modifiedDate ?? base?.remoteModified ?? loc.modifiedDate
                let sameMd5 = (rem.md5Checksum != nil && rem.md5Checksum == base?.md5Checksum)
                let sameSizeUnchanged: Bool = {
                    guard loc.size == rem.size && rem.size > 0 else { return false }
                    if sameMd5 { return true }
                    // When no prior manifest exists (e.g. re-added pair or migrated folder), identical path + byte size means already downloaded!
                    guard let base = base else { return true }
                    if loc.size == base.size {
                        if rem.modifiedDate == nil { return true }
                        if Self.isSameModifiedTime(remDate, base.remoteModified) { return true }
                        if Self.isSameModifiedTime(loc.modifiedDate, remDate) { return true }
                    }
                    return Self.isSameModifiedTime(loc.modifiedDate, remDate)
                }()

                if sameSizeUnchanged || (loc.size == rem.size && Self.isSameModifiedTime(loc.modifiedDate, remDate)) {
                    let prevAssetId = base?.photoAssetId
                    manifest.entries[loc.relativePath] = ManifestEntry(
                        relativePath: loc.relativePath,
                        size: loc.size,
                        localModified: loc.modifiedDate,
                        remoteModified: remDate,
                        remoteId: rem.remoteId,
                        md5Checksum: rem.md5Checksum ?? base?.md5Checksum,
                        sha256Hash: base?.sha256Hash,
                        photoAssetId: prevAssetId,
                        offloadedToPhotos: false
                    )
                    #if !PRIVATE_VAULT_APP
                    // Only import to Apple Photos if we haven't already recorded an imported photoAssetId!
                    if pair.autoSaveToPhotosApp,
                       PhotoLibraryImporter.isSupportedMedia(pathOrName: loc.name),
                       (prevAssetId ?? "").isEmpty {
                        plan.append(.importExistingToPhotos(loc, rem))
                    }
                    #endif
                    continue
                }

                let localChanged: Bool
                let remoteChanged: Bool
                if let base = base {
                    localChanged = (loc.size != base.size) || !Self.isSameModifiedTime(loc.modifiedDate, base.localModified)
                    remoteChanged = (rem.size != base.size) || (rem.modifiedDate != nil && !Self.isSameModifiedTime(remDate, base.remoteModified))
                } else {
                    localChanged = (loc.size != rem.size)
                    remoteChanged = (loc.size != rem.size)
                }

                switch pair.direction {
                case .downloadOnly:
                    if remoteChanged || loc.size != rem.size {
                        plan.append(.download(rem))
                    }
                case .uploadOnly:
                    if localChanged || loc.size != rem.size {
                        plan.append(.upload(loc, existingRemote: rem))
                    }
                case .twoWay:
                    if remoteChanged && !localChanged {
                        plan.append(.download(rem))
                    } else if localChanged && !remoteChanged {
                        plan.append(.upload(loc, existingRemote: rem))
                    } else if localChanged && remoteChanged {
                        switch pair.conflictPolicy {
                        case .newestWins:
                            if loc.modifiedDate > remDate.addingTimeInterval(3.5) {
                                plan.append(.upload(loc, existingRemote: rem))
                            } else {
                                plan.append(.download(rem))
                            }
                        case .preferRemote:
                            plan.append(.download(rem))
                        case .preferLocal:
                            plan.append(.upload(loc, existingRemote: rem))
                        case .keepBoth:
                            plan.append(.conflictKeepBoth(loc, rem))
                        }
                    }
                }

            case (.none, .some(let rem)):
                // If this remote file was already verified as an exact content duplicate, never download it again!
                if let base = base, base.skippedAsDuplicate == true, base.size == rem.size {
                    continue
                }
                // If another folder in this SAME tab library already holds this exact (Album + Filename + ByteSize), skip downloading a 2nd duplicate!
                if rem.size > 0 && libraryWideIndex.albumNameSizeKeys.contains(Self.albumFileNameSizeKey(relativePath: rem.relativePath, size: rem.size)) {
                    let nowDate = rem.modifiedDate ?? Date()
                    manifest.entries[rem.relativePath] = ManifestEntry(
                        relativePath: rem.relativePath,
                        size: rem.size,
                        localModified: nowDate,
                        remoteModified: nowDate,
                        remoteId: rem.remoteId,
                        md5Checksum: rem.md5Checksum,
                        skippedAsDuplicate: true
                    )
                    continue
                }
                let remDate = rem.modifiedDate ?? Date()
                switch pair.direction {
                case .downloadOnly:
                    plan.append(.download(rem))
                case .uploadOnly:
                    if base != nil && pair.propagateDeletes {
                        plan.append(.deleteRemote(rem))
                    }
                case .twoWay:
                    if let base = base {
                        if base.offloadedToPhotos == true && pair.removeLocalCopyAfterPhotosImport {
                            let remoteAlsoUpdated = (rem.size != base.size) || (rem.modifiedDate != nil && !Self.isSameModifiedTime(remDate, base.remoteModified))
                            if remoteAlsoUpdated {
                                plan.append(.download(rem))
                            }
                        } else {
                            // Existed at last sync, now deleted on iPad
                            let remoteAlsoUpdated = (rem.size != base.size) || (rem.modifiedDate != nil && !Self.isSameModifiedTime(remDate, base.remoteModified))
                            if pair.propagateDeletes && !remoteAlsoUpdated {
                                plan.append(.deleteRemote(rem))
                            } else {
                                plan.append(.download(rem))
                            }
                        }
                    } else {
                        // Newly added on remote
                        plan.append(.download(rem))
                    }
                }

            case (.some(let loc), .none):
                switch pair.direction {
                case .uploadOnly:
                    plan.append(.upload(loc, existingRemote: nil))
                case .downloadOnly:
                    if base != nil && pair.propagateDeletes {
                        plan.append(.deleteLocal(loc))
                    }
                case .twoWay:
                    if let base = base {
                        // Existed at last sync, now deleted on remote
                        let localAlsoUpdated = (loc.size != base.size) || !Self.isSameModifiedTime(loc.modifiedDate, base.localModified)
                        if pair.propagateDeletes && !localAlsoUpdated {
                            plan.append(.deleteLocal(loc))
                        } else {
                            plan.append(.upload(loc, existingRemote: nil))
                        }
                    } else {
                        // Newly created on iPad
                        plan.append(.upload(loc, existingRemote: nil))
                    }
                }

            case (.none, .none):
                if let bKey = base?.relativePath {
                    manifest.entries.removeValue(forKey: bKey)
                }
                manifest.entries.removeValue(forKey: relPath)
            }
        }

        let runMode = pair.privacyMode
        self.mutateSyncState(for: runMode) {
            $0.totalSteps = plan.count
            $0.completedSteps = 0
        }

        if plan.isEmpty {
            manifest.updatedAt = Date()
            try? manifest.save()
            var extraNotes: [String] = []
            if adoptedFromOrphans > 0 { extraNotes.append("Đã kế thừa \(adoptedFromOrphans) tệp sẵn có") }
            if preCleanedDuplicates > 0 { extraNotes.append("Đã dọn \(preCleanedDuplicates) tệp trùng lặp") }
            let suffix = extraNotes.isEmpty ? "" : " • " + extraNotes.joined(separator: " • ")
            return SyncRunRecord(
                id: UUID(),
                pairId: pair.id,
                pairTitle: pair.displayScanTarget,
                provider: pair.provider,
                privacyMode: pair.privacyMode,
                startedAt: startedAt,
                finishedAt: Date(),
                downloadedCount: 0,
                uploadedCount: 0,
                deletedCount: preCleanedDuplicates,
                errorCount: 0,
                bytesDownloaded: 0,
                bytesUploaded: 0,
                succeeded: true,
                summaryMessage: "Mọi tệp đều đã đồng bộ mới nhất (\(effectiveLocalMap.count) tệp)\(suffix)",
                events: []
            )
        }

        // Seed size -> local file URLs map from BOTH this pair's folder AND the entire tab library root
        // so SHA-256 verification prevents any duplicate file across the whole tab!
        var localFilesBySize: [Int64: [URL]] = libraryWideIndex.filesBySize
        for (_, locEntry) in effectiveLocalMap where locEntry.size > 0 {
            localFilesBySize[locEntry.size, default: []].append(locEntry.url)
        }
        var sha256Cache: [String: String] = [:]

        var opsSinceManifestSave = 0
        var quotaStopped = false

        for op in plan {
            if Task.isCancelled { break }

            switch op {
            case .download(let rem):
                let destURL = Self.localURL(root: localRoot, relativePath: rem.relativePath)
                let existingLocalEntry = localByCanonical[RemoteItem.canonicalLookupKey(rem.relativePath)]
                let existingSize = existingLocalEntry?.size ?? 0

                if !StorageQuotaManager.canSafelyDownload(
                    incomingBytes: rem.size,
                    replacingLocalBytes: existingSize,
                    reserveBytes: reserveBytes
                ) {
                    quotaStopped = true
                    errorCount += 1
                    events.append(
                        SyncFileEvent(
                            relativePath: rem.relativePath,
                            action: .skippedQuota,
                            detail: "Bỏ qua tải về để giữ dung lượng trống an toàn trên iPad (\(StorageQuotaManager.formatBytes(reserveBytes)))."
                        )
                    )
                    self.mutateSyncState(for: runMode) { $0.completedSteps += 1 }
                    continue
                }

                self.mutateSyncState(for: runMode) { $0.statusMessage = "Đang tải về: \(rem.name)" }
                do {
                    if let s = smbSession {
                        try await s.downloadFile(
                            relativePath: rem.relativePath,
                            to: destURL,
                            expectedModifiedDate: rem.modifiedDate
                        )
                    } else if let g = driveSession, let fileId = rem.remoteId {
                        try await g.downloadFile(
                            fileId: fileId,
                            to: destURL,
                            expectedModifiedDate: rem.modifiedDate
                        )
                    }

                    let localAttrs = try? FileManager.default.attributesOfItem(atPath: destURL.path)
                    let finalLocalDate = (localAttrs?[.modificationDate] as? Date) ?? rem.modifiedDate ?? Date()
                    let finalSize = (localAttrs?[.size] as? NSNumber)?.int64Value ?? rem.size

                    // Content-level SHA-256 duplicate check against same-size files already in this folder!
                    var newFileSha: String? = nil
                    if finalSize > 0, let sameSizeCandidates = localFilesBySize[finalSize] {
                        let destStdPath = destURL.resolvingSymlinksInPath().standardizedFileURL.path
                        let otherCandidates = sameSizeCandidates.filter {
                            $0.resolvingSymlinksInPath().standardizedFileURL.path != destStdPath &&
                            FileManager.default.fileExists(atPath: $0.path)
                        }
                        if !otherCandidates.isEmpty {
                            let downloadedSha = Self.computePlaintextSHA256(at: destURL, isPrivateVault: false)
                            newFileSha = downloadedSha
                            if let dlSha = downloadedSha {
                                var isExactDuplicateOfExisting = false
                                for candidateURL in otherCandidates {
                                    let cacheKey = candidateURL.resolvingSymlinksInPath().standardizedFileURL.path
                                    let candSha: String?
                                    if let cached = sha256Cache[cacheKey] {
                                        candSha = cached
                                    } else {
                                        let computed = Self.computePlaintextSHA256(
                                            at: candidateURL,
                                            isPrivateVault: pair.privacyMode == .privateVault
                                        )
                                        if let c = computed { sha256Cache[cacheKey] = c }
                                        candSha = computed
                                    }
                                    if candSha == dlSha {
                                        isExactDuplicateOfExisting = true
                                        break
                                    }
                                }

                                if isExactDuplicateOfExisting {
                                    // Exact binary duplicate of an already-downloaded file in this folder -> discard duplicate & remember in manifest!
                                    try? FileManager.default.removeItem(at: destURL)
                                    manifest.entries[rem.relativePath] = ManifestEntry(
                                        relativePath: rem.relativePath,
                                        size: finalSize,
                                        localModified: finalLocalDate,
                                        remoteModified: rem.modifiedDate ?? finalLocalDate,
                                        remoteId: rem.remoteId,
                                        md5Checksum: rem.md5Checksum,
                                        sha256Hash: dlSha,
                                        skippedAsDuplicate: true
                                    )
                                    self.mutateSyncState(for: runMode) { $0.completedSteps += 1 }
                                    opsSinceManifestSave += 1
                                    if opsSinceManifestSave >= 5 {
                                        manifest.updatedAt = Date()
                                        try? manifest.save()
                                        opsSinceManifestSave = 0
                                    }
                                    continue
                                }
                            }
                        }
                    }

                    if pair.privacyMode == .privateVault {
                        try VaultCryptoService.shared.encryptFileInPlace(at: destURL, preservingModifiedDate: finalLocalDate)
                    }

                    if finalSize > 0 {
                        let destStd = destURL.resolvingSymlinksInPath().standardizedFileURL.path
                        if let sha = newFileSha {
                            sha256Cache[destStd] = sha
                        }
                        localFilesBySize[finalSize, default: []].append(destURL)
                    }

                    let prevManifestEntry = manifestByCanonical[RemoteItem.canonicalLookupKey(rem.relativePath)]
                    var importedAssetId: String? = prevManifestEntry?.photoAssetId
                    var wasOffloaded = false

                    #if !PRIVATE_VAULT_APP
                    if pair.autoSaveToPhotosApp,
                       (importedAssetId ?? "").isEmpty,
                       PhotoLibraryImporter.isSupportedMedia(pathOrName: destURL.lastPathComponent) {
                        let albumName = PhotoLibraryImporter.albumTitle(for: rem.relativePath, fallbackPairTitle: pair.title)
                        do {
                            let newAssetId = try await PhotoLibraryImporter.shared.importMedia(at: destURL, albumTitle: albumName)
                            importedAssetId = newAssetId
                            photosImportedCount += 1
                            if pair.removeLocalCopyAfterPhotosImport {
                                try? FileManager.default.removeItem(at: destURL)
                                wasOffloaded = true
                            }
                            events.append(
                                SyncFileEvent(
                                    relativePath: rem.relativePath,
                                    action: .importedToPhotos,
                                    detail: "Đã thêm vào Album '\(albumName)'"
                                )
                            )
                        } catch {
                            events.append(
                                SyncFileEvent(
                                    relativePath: rem.relativePath,
                                    action: .error,
                                    detail: "Tải xong nhưng chưa lưu được vào Ảnh: \(error.localizedDescription)"
                                )
                            )
                        }
                    }
                    #endif

                    manifest.entries[rem.relativePath] = ManifestEntry(
                        relativePath: rem.relativePath,
                        size: finalSize,
                        localModified: finalLocalDate,
                        remoteModified: rem.modifiedDate ?? finalLocalDate,
                        remoteId: rem.remoteId,
                        md5Checksum: rem.md5Checksum,
                        sha256Hash: newFileSha,
                        photoAssetId: importedAssetId,
                        offloadedToPhotos: wasOffloaded
                    )
                    downloadedCount += 1
                    bytesDownloaded += finalSize
                    events.append(
                        SyncFileEvent(
                            relativePath: rem.relativePath,
                            action: .downloaded,
                            bytesTransferred: finalSize
                        )
                    )
                } catch {
                    errorCount += 1
                    events.append(
                        SyncFileEvent(
                            relativePath: rem.relativePath,
                            action: .error,
                            detail: "Lỗi tải về: \(error.localizedDescription)"
                        )
                    )
                }

            case .importExistingToPhotos(let loc, let rem):
                #if !PRIVATE_VAULT_APP
                self.mutateSyncState(for: runMode) { $0.statusMessage = "Đang đưa vào Ảnh: \(loc.name)" }
                let albumName = PhotoLibraryImporter.albumTitle(for: loc.relativePath, fallbackPairTitle: pair.title)
                do {
                    let assetId = try await PhotoLibraryImporter.shared.importMedia(at: loc.url, albumTitle: albumName)
                    photosImportedCount += 1
                    var wasOffloaded = false
                    if pair.removeLocalCopyAfterPhotosImport {
                        try? FileManager.default.removeItem(at: loc.url)
                        wasOffloaded = true
                    }
                    manifest.entries[loc.relativePath] = ManifestEntry(
                        relativePath: loc.relativePath,
                        size: loc.size,
                        localModified: loc.modifiedDate,
                        remoteModified: rem.modifiedDate ?? loc.modifiedDate,
                        remoteId: rem.remoteId,
                        photoAssetId: assetId,
                        offloadedToPhotos: wasOffloaded
                    )
                    events.append(
                        SyncFileEvent(
                            relativePath: loc.relativePath,
                            action: .importedToPhotos,
                            bytesTransferred: loc.size,
                            detail: "Album: \(albumName)"
                        )
                    )
                } catch {
                    errorCount += 1
                    events.append(
                        SyncFileEvent(
                            relativePath: loc.relativePath,
                            action: .error,
                            detail: error.localizedDescription
                        )
                    )
                }
                #endif

            case .upload(let loc, let existingRemote):
                self.mutateSyncState(for: runMode) { $0.statusMessage = "Đang đẩy lên: \(loc.name)" }
                do {
                    var uploadedRemoteDate = loc.modifiedDate
                    var uploadedRemoteId = existingRemote?.remoteId

                    var uploadSourceURL = loc.url
                    var needsCleanupTemp = false
                    if pair.privacyMode == .privateVault && VaultCryptoService.shared.isEncryptedFile(at: loc.url) {
                        uploadSourceURL = try VaultCryptoService.shared.decryptToEphemeralTempFile(from: loc.url)
                        needsCleanupTemp = (uploadSourceURL != loc.url)
                    }
                    defer {
                        if needsCleanupTemp && FileManager.default.fileExists(atPath: uploadSourceURL.path) {
                            try? FileManager.default.removeItem(at: uploadSourceURL)
                        }
                    }

                    if let s = smbSession {
                        uploadedRemoteDate = try await s.uploadFile(
                            from: uploadSourceURL,
                            toRelativePath: loc.relativePath,
                            overwritingExisting: existingRemote != nil
                        )
                    } else if let g = driveSession {
                        let res = try await g.uploadFile(
                            from: uploadSourceURL,
                            toRelativePath: loc.relativePath,
                            existingFileId: existingRemote?.remoteId
                        )
                        uploadedRemoteId = res.fileId
                        uploadedRemoteDate = res.modifiedDate
                    }

                    manifest.entries[loc.relativePath] = ManifestEntry(
                        relativePath: loc.relativePath,
                        size: loc.size,
                        localModified: loc.modifiedDate,
                        remoteModified: uploadedRemoteDate,
                        remoteId: uploadedRemoteId
                    )
                    uploadedCount += 1
                    bytesUploaded += loc.size
                    events.append(
                        SyncFileEvent(
                            relativePath: loc.relativePath,
                            action: .uploaded,
                            bytesTransferred: loc.size
                        )
                    )
                } catch {
                    errorCount += 1
                    events.append(
                        SyncFileEvent(
                            relativePath: loc.relativePath,
                            action: .error,
                            detail: "Lỗi đẩy lên: \(error.localizedDescription)"
                        )
                    )
                }

            case .conflictKeepBoth(let loc, let rem):
                self.mutateSyncState(for: runMode) { $0.statusMessage = "Xử lý xung đột: \(loc.name)" }
                do {
                    let conflictRel = Self.makeConflictRelativePath(for: loc.relativePath)
                    let conflictURL = Self.localURL(root: localRoot, relativePath: conflictRel)
                    let conflictDir = conflictURL.deletingLastPathComponent()
                    if !FileManager.default.fileExists(atPath: conflictDir.path) {
                        try FileManager.default.createDirectory(at: conflictDir, withIntermediateDirectories: true)
                    }
                    try FileManager.default.moveItem(at: loc.url, to: conflictURL)

                    // Upload renamed iPad copy so both sides keep it
                    var conflictRemoteDate = loc.modifiedDate
                    var conflictRemoteId: String? = nil
                    var conflictUploadURL = conflictURL
                    var cleanupConflictTemp = false
                    if pair.privacyMode == .privateVault && VaultCryptoService.shared.isEncryptedFile(at: conflictURL) {
                        conflictUploadURL = try VaultCryptoService.shared.decryptToEphemeralTempFile(from: conflictURL)
                        cleanupConflictTemp = (conflictUploadURL != conflictURL)
                    }
                    defer {
                        if cleanupConflictTemp && FileManager.default.fileExists(atPath: conflictUploadURL.path) {
                            try? FileManager.default.removeItem(at: conflictUploadURL)
                        }
                    }

                    if let s = smbSession {
                        conflictRemoteDate = try await s.uploadFile(
                            from: conflictUploadURL,
                            toRelativePath: conflictRel,
                            overwritingExisting: false
                        )
                    } else if let g = driveSession {
                        let res = try await g.uploadFile(
                            from: conflictUploadURL,
                            toRelativePath: conflictRel,
                            existingFileId: nil
                        )
                        conflictRemoteId = res.fileId
                        conflictRemoteDate = res.modifiedDate
                    }
                    manifest.entries[conflictRel] = ManifestEntry(
                        relativePath: conflictRel,
                        size: loc.size,
                        localModified: loc.modifiedDate,
                        remoteModified: conflictRemoteDate,
                        remoteId: conflictRemoteId
                    )
                    uploadedCount += 1
                    bytesUploaded += loc.size

                    // Download remote version to original path
                    let destURL = Self.localURL(root: localRoot, relativePath: rem.relativePath)
                    if StorageQuotaManager.canSafelyDownload(
                        incomingBytes: rem.size,
                        replacingLocalBytes: 0,
                        reserveBytes: reserveBytes
                    ) {
                        if let s = smbSession {
                            try await s.downloadFile(
                                relativePath: rem.relativePath,
                                to: destURL,
                                expectedModifiedDate: rem.modifiedDate
                            )
                        } else if let g = driveSession, let fileId = rem.remoteId {
                            try await g.downloadFile(
                                fileId: fileId,
                                to: destURL,
                                expectedModifiedDate: rem.modifiedDate
                            )
                        }
                        let finalDate = rem.modifiedDate ?? Date()
                        if pair.privacyMode == .privateVault {
                            try VaultCryptoService.shared.encryptFileInPlace(at: destURL, preservingModifiedDate: finalDate)
                        }
                        manifest.entries[rem.relativePath] = ManifestEntry(
                            relativePath: rem.relativePath,
                            size: rem.size,
                            localModified: finalDate,
                            remoteModified: finalDate,
                            remoteId: rem.remoteId
                        )
                        downloadedCount += 1
                        bytesDownloaded += rem.size
                    }

                    events.append(
                        SyncFileEvent(
                            relativePath: rem.relativePath,
                            action: .conflictResolved,
                            bytesTransferred: loc.size + rem.size,
                            detail: "Đã giữ bản trên iPad thành \(conflictRel)"
                        )
                    )
                } catch {
                    errorCount += 1
                    events.append(
                        SyncFileEvent(
                            relativePath: loc.relativePath,
                            action: .error,
                            detail: "Lỗi xử lý xung đột: \(error.localizedDescription)"
                        )
                    )
                }

            case .deleteLocal(let loc):
                self.mutateSyncState(for: runMode) { $0.statusMessage = "Xoá tệp cục bộ: \(loc.name)" }
                do {
                    if FileManager.default.fileExists(atPath: loc.url.path) {
                        try FileManager.default.removeItem(at: loc.url)
                    }
                    manifest.entries.removeValue(forKey: loc.relativePath)
                    deletedCount += 1
                    events.append(SyncFileEvent(relativePath: loc.relativePath, action: .deletedLocal))
                } catch {
                    errorCount += 1
                    events.append(
                        SyncFileEvent(
                            relativePath: loc.relativePath,
                            action: .error,
                            detail: "Không xoá được tệp cục bộ: \(error.localizedDescription)"
                        )
                    )
                }

            case .deleteRemote(let rem):
                self.mutateSyncState(for: runMode) { $0.statusMessage = "Xoá trên nguồn: \(rem.name)" }
                do {
                    if let s = smbSession {
                        try await s.deleteRemoteFile(relativePath: rem.relativePath)
                    } else if let g = driveSession, let fileId = rem.remoteId {
                        try await g.trashFile(fileId: fileId)
                    }
                    manifest.entries.removeValue(forKey: rem.relativePath)
                    deletedCount += 1
                    events.append(SyncFileEvent(relativePath: rem.relativePath, action: .deletedRemote))
                } catch {
                    errorCount += 1
                    events.append(
                        SyncFileEvent(
                            relativePath: rem.relativePath,
                            action: .error,
                            detail: "Không xoá được trên nguồn: \(error.localizedDescription)"
                        )
                    )
                }
            }

            self.mutateSyncState(for: runMode) { $0.completedSteps += 1 }
            opsSinceManifestSave += 1
            if opsSinceManifestSave >= 5 {
                manifest.updatedAt = Date()
                try? manifest.save()
                opsSinceManifestSave = 0
            }
        }

        manifest.updatedAt = Date()
        try? manifest.save()

        // Final post-sync deduplication sweep across the tab library so zero duplicate copies can ever remain after downloading
        let postCleanedDuplicates = await Task.detached(priority: .userInitiated) {
            Self.deduplicateLibraryFiles(
                targetPairFolder: localRoot,
                isPrivateVault: pair.privacyMode == .privateVault,
                activePairFolderNamesLower: activeFolderNamesInMode
            )
        }.value

        let succeeded = (errorCount == 0) && !Task.isCancelled
        var summaryParts: [String] = []
        let totalCleanedDuplicates = preCleanedDuplicates + postCleanedDuplicates
        let totalDeletedCount = deletedCount + totalCleanedDuplicates
        if downloadedCount > 0 { summaryParts.append("Tải về \(downloadedCount)") }
        if adoptedFromOrphans > 0 { summaryParts.append("Kế thừa \(adoptedFromOrphans) tệp cũ") }
        if photosImportedCount > 0 { summaryParts.append("Đưa vào Ảnh \(photosImportedCount)") }
        if uploadedCount > 0 { summaryParts.append("Đẩy lên \(uploadedCount)") }
        if deletedCount > 0 { summaryParts.append("Xoá \(deletedCount)") }
        if totalCleanedDuplicates > 0 { summaryParts.append("Dọn trùng \(totalCleanedDuplicates)") }
        if quotaStopped { summaryParts.append("Chạm ngưỡng bảo vệ bộ nhớ trống") }
        if errorCount > 0 && !quotaStopped { summaryParts.append("Lỗi \(errorCount)") }
        if Task.isCancelled { summaryParts.append("Đã huỷ giữa chừng") }
        let summary = summaryParts.isEmpty ? "Đồng bộ hoàn tất." : summaryParts.joined(separator: " • ")

        return SyncRunRecord(
            id: UUID(),
            pairId: pair.id,
            pairTitle: pair.displayScanTarget,
            provider: pair.provider,
            privacyMode: pair.privacyMode,
            startedAt: startedAt,
            finishedAt: Date(),
            downloadedCount: downloadedCount,
            uploadedCount: uploadedCount,
            deletedCount: totalDeletedCount,
            errorCount: errorCount,
            bytesDownloaded: bytesDownloaded,
            bytesUploaded: bytesUploaded,
            succeeded: succeeded,
            summaryMessage: summary,
            events: events
        )
    }

    // MARK: - Local Filesystem Helpers

    nonisolated static func localURL(root: URL, relativePath: String) -> URL {
        let parts = RemoteItem.normalizeRelativePath(relativePath).split(separator: "/").map(String.init)
        var current = root
        for (idx, part) in parts.enumerated() {
            let isDir = idx < (parts.count - 1)
            current = current.appendingPathComponent(part, isDirectory: isDir)
        }
        return current
    }

    nonisolated static func makeConflictRelativePath(for relativePath: String) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = fmt.string(from: Date())

        let ns = relativePath as NSString
        let ext = ns.pathExtension
        let withoutExt = ns.deletingPathExtension
        if ext.isEmpty {
            return "\(withoutExt) (iPad-\(stamp))"
        }
        return "\(withoutExt) (iPad-\(stamp)).\(ext)"
    }

    nonisolated static func computePlaintextSHA256(at url: URL, isPrivateVault: Bool) -> String? {
        if isPrivateVault && VaultCryptoService.shared.isEncryptedFile(at: url) {
            if let tempDec = try? VaultCryptoService.shared.decryptToEphemeralTempFile(from: url) {
                defer {
                    if tempDec != url {
                        try? FileManager.default.removeItem(at: tempDec)
                    }
                }
                return streamFileSHA256(at: tempDec)
            }
            return nil
        }
        return streamFileSHA256(at: url)
    }

    nonisolated private static func streamFileSHA256(at url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            guard let chunk = try? handle.read(upToCount: 512 * 1024), !chunk.isEmpty else {
                break
            }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    struct LibraryWideFileIndex: Sendable {
        var filesBySize: [Int64: [URL]] = [:]
        var albumNameSizeKeys: Set<String> = []
    }

    nonisolated static func albumFileNameSizeKey(relativePath: String, size: Int64) -> String {
        let norm = RemoteItem.normalizeRelativePath(relativePath)
        let segs = norm.split(separator: "/").map(String.init)
        let fileName = (segs.last ?? norm).lowercased()
        let parentAlbum = (segs.dropLast().last ?? "").lowercased()
        return "\(parentAlbum)|\(fileName)|\(size)"
    }

    nonisolated static func scanEntireLibraryIndex(
        isPrivateVault: Bool,
        excludingPairRoot: URL
    ) -> LibraryWideFileIndex {
        var index = LibraryWideFileIndex()
        let libraryRoot = isPrivateVault
            ? VaultStorageConfig.privateVaultFoldersRootURL()
            : VaultStorageConfig.publicDocumentsRootURL()
        let resolvedLibRoot = libraryRoot.resolvingSymlinksInPath().standardizedFileURL
        let excludedPrefix = excludingPairRoot.resolvingSymlinksInPath().standardizedFileURL.path

        guard let enumerator = FileManager.default.enumerator(
            at: resolvedLibRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return index
        }

        let libPath = resolvedLibRoot.path
        for case let fileURL as URL in enumerator {
            let name = fileURL.lastPathComponent
            if name.hasPrefix(".ipadsync_") || RemoteItem.isSystemJunkFile(name: name) { continue }
            let resolvedFull = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
            if resolvedFull == excludedPrefix || resolvedFull.hasPrefix(excludedPrefix + "/") {
                continue
            }
            guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  vals.isRegularFile == true else { continue }
            let logicalSize = isPrivateVault
                ? VaultCryptoService.shared.logicalPlaintextSize(of: fileURL)
                : Int64(vals.fileSize ?? 0)
            guard logicalSize > 0 else { continue }

            index.filesBySize[logicalSize, default: []].append(fileURL)
            if resolvedFull.hasPrefix(libPath) {
                let rel = RemoteItem.normalizeRelativePath(String(resolvedFull.dropFirst(libPath.count)))
                index.albumNameSizeKeys.insert(albumFileNameSizeKey(relativePath: rel, size: logicalSize))
            }
        }
        return index
    }

    /// Adopts (moves) existing files from deleted-config orphan folders in the same tab directly into `intoPairFolder`
    /// whenever `(album + filename + byteSize)` or `(filename + byteSize)` matches a remote file, preventing re-downloads & duplicates!
    nonisolated static func adoptMatchingOrphanFiles(
        intoPairFolder: URL,
        remoteItems: [RemoteItem],
        isPrivateVault: Bool,
        activePairFolderNamesLower: Set<String>
    ) -> Int {
        guard !remoteItems.isEmpty else { return 0 }
        let libraryRoot = isPrivateVault
            ? VaultStorageConfig.privateVaultFoldersRootURL()
            : VaultStorageConfig.publicDocumentsRootURL()
        let resolvedLibRoot = libraryRoot.resolvingSymlinksInPath().standardizedFileURL
        let resolvedTargetRoot = intoPairFolder.resolvingSymlinksInPath().standardizedFileURL.path
        let fm = FileManager.default

        guard let topDirs = try? fm.contentsOfDirectory(
            at: resolvedLibRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        let orphanDirs = topDirs.filter { dirURL in
            let full = dirURL.resolvingSymlinksInPath().standardizedFileURL.path
            if full == resolvedTargetRoot { return false }
            return !activePairFolderNamesLower.contains(dirURL.lastPathComponent.lowercased())
        }
        guard !orphanDirs.isEmpty else { return 0 }

        var byAlbumNameSize: [String: [URL]] = [:]
        var byNameSize: [String: [URL]] = [:]

        for orphanDir in orphanDirs {
            let orphanPrefix = orphanDir.resolvingSymlinksInPath().standardizedFileURL.path
            guard let enumerator = fm.enumerator(
                at: orphanDir,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for case let fileURL as URL in enumerator {
                let name = fileURL.lastPathComponent.precomposedStringWithCanonicalMapping
                if name.hasPrefix(".ipadsync_") || RemoteItem.isSystemJunkFile(name: name) { continue }
                guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      vals.isRegularFile == true else { continue }
                let logicalSize = isPrivateVault
                    ? VaultCryptoService.shared.logicalPlaintextSize(of: fileURL)
                    : Int64(vals.fileSize ?? 0)
                guard logicalSize > 0 else { continue }

                let resolvedFull = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
                let relInOrphan = resolvedFull.hasPrefix(orphanPrefix)
                    ? RemoteItem.normalizeRelativePath(String(resolvedFull.dropFirst(orphanPrefix.count)))
                    : name
                let exactKey = albumFileNameSizeKey(relativePath: relInOrphan, size: logicalSize)
                let looseKey = "\(name.lowercased())|\(logicalSize)"

                byAlbumNameSize[exactKey, default: []].append(fileURL)
                byNameSize[looseKey, default: []].append(fileURL)
            }
        }

        guard !byNameSize.isEmpty else { return 0 }

        var adoptedCount = 0
        var usedPaths = Set<String>()

        for rem in remoteItems where rem.size > 0 {
            let destURL = localURL(root: intoPairFolder, relativePath: rem.relativePath)
            if fm.fileExists(atPath: destURL.path) { continue }

            let exactKey = albumFileNameSizeKey(relativePath: rem.relativePath, size: rem.size)
            let looseKey = "\(rem.name.precomposedStringWithCanonicalMapping.lowercased())|\(rem.size)"

            var chosenOrphanURL: URL? = nil
            if let exactList = byAlbumNameSize[exactKey] {
                chosenOrphanURL = exactList.first { !usedPaths.contains($0.path) && fm.fileExists(atPath: $0.path) }
            }
            if chosenOrphanURL == nil, let looseList = byNameSize[looseKey] {
                chosenOrphanURL = looseList.first { !usedPaths.contains($0.path) && fm.fileExists(atPath: $0.path) }
            }

            guard let srcURL = chosenOrphanURL else { continue }
            let destParent = destURL.deletingLastPathComponent()
            if !fm.fileExists(atPath: destParent.path) {
                try? fm.createDirectory(at: destParent, withIntermediateDirectories: true)
            }
            if (try? fm.moveItem(at: srcURL, to: destURL)) != nil {
                usedPaths.insert(srcURL.path)
                adoptedCount += 1
            }
        }

        for orphanDir in orphanDirs {
            pruneEmptyDirectoriesBottomUp(at: orphanDir)
        }

        return adoptedCount
    }

    @discardableResult
    nonisolated private static func pruneEmptyDirectoriesBottomUp(at dirURL: URL) -> Bool {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else {
            return false
        }

        var hasRemainingEntries = false
        for child in children {
            let name = child.lastPathComponent
            if RemoteItem.isSystemJunkFile(name: name) {
                try? fm.removeItem(at: child)
                continue
            }
            let isDir = (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir {
                let removed = pruneEmptyDirectoriesBottomUp(at: child)
                if !removed {
                    hasRemainingEntries = true
                }
            } else {
                hasRemainingEntries = true
            }
        }

        if !hasRemainingEntries {
            if (try? fm.removeItem(at: dirURL)) != nil {
                return true
            }
        }
        return false
    }

    /// Scans the active library root (Public or Private) to remove exact binary duplicates (same logical size + same SHA-256),
    /// preferring files inside active `SyncPair` folders over leftover/orphan folders and clean names over `(1)` / `(iPad-...)` copies.
    nonisolated static func deduplicateLibraryFiles(
        targetPairFolder: URL?,
        isPrivateVault: Bool,
        activePairFolderNamesLower: Set<String>
    ) -> Int {
        let libraryRoot = isPrivateVault
            ? VaultStorageConfig.privateVaultFoldersRootURL()
            : VaultStorageConfig.publicDocumentsRootURL()
        let resolvedLibRoot = libraryRoot.resolvingSymlinksInPath().standardizedFileURL
        let resolvedPairPath = targetPairFolder?.resolvingSymlinksInPath().standardizedFileURL.path

        guard let enumerator = FileManager.default.enumerator(
            at: resolvedLibRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        struct Candidate {
            let url: URL
            let fullPath: String
            let topFolderLower: String
            let inTargetPair: Bool
            let inActivePair: Bool
            let hasCopySuffix: Bool
        }

        var byLogicalSize: [Int64: [Candidate]] = [:]
        let libPrefix = resolvedLibRoot.path

        for case let fileURL as URL in enumerator {
            let name = fileURL.lastPathComponent
            if name.hasPrefix(".ipadsync_") || RemoteItem.isSystemJunkFile(name: name) { continue }
            guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  vals.isRegularFile == true else { continue }
            let logicalSize = isPrivateVault
                ? VaultCryptoService.shared.logicalPlaintextSize(of: fileURL)
                : Int64(vals.fileSize ?? 0)
            guard logicalSize > 0 else { continue }

            let resolvedFull = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
            guard resolvedFull.hasPrefix(libPrefix) else { continue }
            let rel = RemoteItem.normalizeRelativePath(String(resolvedFull.dropFirst(libPrefix.count)))
            let topSeg = rel.split(separator: "/").first.map(String.init)?.lowercased() ?? ""
            let stem = fileURL.deletingPathExtension().lastPathComponent
            let looksLikeCopy = stem.contains("(iPad-") || stem.range(of: #"\(\d+\)$"#, options: .regularExpression) != nil
            let isInsideTarget = resolvedPairPath.map { resolvedFull == $0 || resolvedFull.hasPrefix($0 + "/") } ?? false

            byLogicalSize[logicalSize, default: []].append(
                Candidate(
                    url: fileURL,
                    fullPath: resolvedFull,
                    topFolderLower: topSeg,
                    inTargetPair: isInsideTarget,
                    inActivePair: activePairFolderNamesLower.contains(topSeg),
                    hasCopySuffix: looksLikeCopy
                )
            )
        }

        var removedCount = 0
        for (_, group) in byLogicalSize where group.count > 1 {
            // Sort so the best canonical copy to KEEP comes first!
            let sorted = group.sorted { a, b in
                if a.inActivePair != b.inActivePair { return a.inActivePair && !b.inActivePair }
                if a.inTargetPair != b.inTargetPair { return a.inTargetPair && !b.inTargetPair }
                if a.hasCopySuffix != b.hasCopySuffix { return !a.hasCopySuffix && b.hasCopySuffix }
                return a.fullPath.count < b.fullPath.count
            }

            var seenHashes = Set<String>()
            for cand in sorted {
                guard let sha = computePlaintextSHA256(at: cand.url, isPrivateVault: isPrivateVault) else {
                    continue
                }
                if seenHashes.contains(sha) {
                    if (try? FileManager.default.removeItem(at: cand.url)) != nil {
                        removedCount += 1
                    }
                } else {
                    seenHashes.insert(sha)
                }
            }
        }

        // Recursively prune any leftover empty orphan directory trees (including empty subfolder hierarchies)
        if let topDirs = try? FileManager.default.contentsOfDirectory(
            at: resolvedLibRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for dirURL in topDirs {
                let folderLower = dirURL.lastPathComponent.lowercased()
                if !activePairFolderNamesLower.contains(folderLower) {
                    pruneEmptyDirectoriesBottomUp(at: dirURL)
                }
            }
        }

        return removedCount
    }

    nonisolated static func scanLocalDirectory(
        rootURL: URL,
        isPrivateVault: Bool = false,
        ignoreSystemJunk: Bool,
        allowedTopSubfolders: Set<String>? = nil
    ) -> [String: LocalFileEntry] {
        var map: [String: LocalFileEntry] = [:]
        let resolvedRootURL = rootURL.resolvingSymlinksInPath().standardizedFileURL
        let standardizedRoot = resolvedRootURL.path
        let fallbackRoot = rootURL.standardizedFileURL.path
        guard let enumerator = FileManager.default.enumerator(
            at: resolvedRootURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
            options: []
        ) else {
            return map
        }

        for case let itemURL as URL in enumerator {
            let name = itemURL.lastPathComponent.precomposedStringWithCanonicalMapping
            if name.hasPrefix(".ipadsync_") {
                continue
            }
            if ignoreSystemJunk && RemoteItem.isSystemJunkFile(name: name) {
                continue
            }
            guard let vals = try? itemURL.resourceValues(forKeys: [
                .isRegularFileKey,
                .fileSizeKey,
                .contentModificationDateKey
            ]), vals.isRegularFile == true else {
                continue
            }

            let resolvedFull = itemURL.resolvingSymlinksInPath().standardizedFileURL.path
            let rawRelative: String
            if resolvedFull.hasPrefix(standardizedRoot) {
                rawRelative = String(resolvedFull.dropFirst(standardizedRoot.count))
            } else {
                let rawFull = itemURL.standardizedFileURL.path
                guard rawFull.hasPrefix(fallbackRoot) else { continue }
                rawRelative = String(rawFull.dropFirst(fallbackRoot.count))
            }
            let rel = RemoteItem.normalizeRelativePath(rawRelative)
            guard !rel.isEmpty else { continue }

            if let allowedTop = allowedTopSubfolders {
                guard let firstSeg = rel.split(separator: "/").first.map(String.init),
                      allowedTop.contains(where: { $0.caseInsensitiveCompare(firstSeg) == .orderedSame }) else {
                    continue
                }
            }

            let logicalSize = isPrivateVault
                ? VaultCryptoService.shared.logicalPlaintextSize(of: itemURL)
                : Int64(vals.fileSize ?? 0)

            map[rel] = LocalFileEntry(
                name: name,
                relativePath: rel,
                url: itemURL,
                size: logicalSize,
                modifiedDate: vals.contentModificationDate ?? Date()
            )
        }
        return map
    }
}
