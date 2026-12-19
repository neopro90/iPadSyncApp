import Foundation
import UIKit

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

@MainActor
final class SyncStore: ObservableObject {
    static let shared = SyncStore()

    private static let autoSyncKey = "ipadsync_auto_sync_on_launch"

    @Published var syncPairs: [SyncPair] = []
    @Published var syncLogs: [SyncRunRecord] = []

    @Published private(set) var isSyncing: Bool = false
    @Published private(set) var activePairId: UUID? = nil
    @Published private(set) var activePrivacyMode: SyncPrivacyMode? = nil
    @Published private(set) var statusMessage: String = "Sẵn sàng đồng bộ"
    @Published private(set) var completedSteps: Int = 0
    @Published private(set) var totalSteps: Int = 0

    @Published var autoSyncOnLaunch: Bool {
        didSet {
            UserDefaults.standard.set(autoSyncOnLaunch, forKey: Self.autoSyncKey)
        }
    }

    private var activeTask: Task<Void, Never>? = nil

    private init() {
        self.autoSyncOnLaunch = UserDefaults.standard.bool(forKey: Self.autoSyncKey)
        Self.ensureStorageDirectoriesReady()
        loadPairs()
        migratePairFoldersIfNeeded()
        loadLogs()
    }

    var progressFraction: Double {
        guard totalSteps > 0 else { return 0 }
        return min(1.0, Double(completedSteps) / Double(totalSteps))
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

    func clearLogs(allowPrivateAccess: Bool = true) {
        if allowPrivateAccess {
            syncLogs.removeAll()
        } else {
            syncLogs.removeAll { !isPrivateLog($0) }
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
        Self.migrateFolderIfNeeded(for: pair)

        if let idx = syncPairs.firstIndex(where: { $0.id == pair.id }) {
            syncPairs[idx] = pair
        } else {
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
        if isSyncing {
            activeTask?.cancel()
        }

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
        if isSyncing {
            activeTask?.cancel()
        }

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
        if isSyncing {
            activeTask?.cancel()
        }
        syncPairs.removeAll()
        syncLogs.removeAll()
        autoSyncOnLaunch = false
        statusMessage = "Sẵn sàng đồng bộ"
        completedSteps = 0
        totalSteps = 0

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

    // MARK: - Sync Execution

    func cancelActiveSync() {
        activeTask?.cancel()
        statusMessage = "Đang huỷ đồng bộ..."
    }

    func syncAllEnabled() {
        guard !isSyncing else { return }
        let targets = syncPairs.filter(\.isEnabled)
        guard !targets.isEmpty else { return }
        runSyncQueue(pairs: targets)
    }

    func syncEnabled(for mode: SyncPrivacyMode) {
        guard !isSyncing else { return }
        let targets = syncPairs.filter { $0.isEnabled && $0.privacyMode == mode }
        guard !targets.isEmpty else { return }
        runSyncQueue(pairs: targets)
    }

    func syncSingle(_ pair: SyncPair) {
        guard !isSyncing else { return }
        runSyncQueue(pairs: [pair])
    }

    #if !PRIVATE_VAULT_APP
    func importExistingLocalFilesToPhotos(_ pair: SyncPair) {
        guard !isSyncing else { return }
        isSyncing = true
        UIApplication.shared.isIdleTimerDisabled = true

        activeTask = Task {
            defer {
                UIApplication.shared.isIdleTimerDisabled = false
                self.isSyncing = false
                self.activePairId = nil
                self.activePrivacyMode = nil
                self.activeTask = nil
                StorageQuotaManager.shared.refresh()
                NotificationCenter.default.post(name: .iPadSyncDidFinishRun, object: nil)
            }

            self.activePairId = pair.id
            self.activePrivacyMode = pair.privacyMode
            self.statusMessage = "Đang kiểm tra quyền truy cập ứng dụng Ảnh..."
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

            self.totalSteps = pending.count
            self.completedSteps = 0

            var importedCount = 0
            var errorCount = 0
            var events: [SyncFileEvent] = []

            for item in pending {
                if Task.isCancelled { break }
                self.statusMessage = "Đang lưu vào Ảnh: \(item.name)"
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
                self.completedSteps += 1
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
            self.statusMessage = summary
        }
    }
    #endif

    private func runSyncQueue(pairs: [SyncPair]) {
        isSyncing = true
        UIApplication.shared.isIdleTimerDisabled = true
        let reserveBytes = StorageQuotaManager.shared.minimumFreeReserveBytes

        activeTask = Task {
            defer {
                UIApplication.shared.isIdleTimerDisabled = false
                self.isSyncing = false
                self.activePairId = nil
                self.activePrivacyMode = nil
                self.activeTask = nil
                StorageQuotaManager.shared.refresh()
                NotificationCenter.default.post(name: .iPadSyncDidFinishRun, object: nil)
            }

            for pair in pairs {
                if Task.isCancelled { break }
                self.activePairId = pair.id
                self.activePrivacyMode = pair.privacyMode
                self.completedSteps = 0
                self.totalSteps = 0
                self.statusMessage = "Đang quét \(pair.displayScanTarget)..."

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
            }

            self.statusMessage = Task.isCancelled ? "Đã huỷ đồng bộ" : "Hoàn tất đồng bộ"
        }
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
        abs(a.timeIntervalSince(b)) <= 2.5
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
        if let allowedTop = pair.allowedTopLevelSubfolders {
            // Prune manifest entries belonging to deselected sibling folders so they are ignored instead of treated as deleted!
            manifest.entries = manifest.entries.filter { relKey, _ in
                guard let firstSeg = relKey.split(separator: "/").first.map(String.init) else { return false }
                return allowedTop.contains(firstSeg)
            }
        }
        var allPathsSet = Set(localMap.keys)
        allPathsSet.formUnion(remoteMap.keys)
        allPathsSet.formUnion(manifest.entries.keys)
        let allPaths = allPathsSet.sorted()

        var plan: [PlannedOperation] = []

        for relPath in allPaths {
            let local = localMap[relPath]
            let remote = remoteMap[relPath]
            let base = manifest.entries[relPath]

            switch (local, remote) {
            case (.some(let loc), .some(let rem)):
                let remDate = rem.modifiedDate ?? loc.modifiedDate
                if loc.size == rem.size && Self.isSameModifiedTime(loc.modifiedDate, remDate) {
                    let prevAssetId = base?.photoAssetId
                    manifest.entries[relPath] = ManifestEntry(
                        relativePath: relPath,
                        size: loc.size,
                        localModified: loc.modifiedDate,
                        remoteModified: remDate,
                        remoteId: rem.remoteId,
                        photoAssetId: prevAssetId,
                        offloadedToPhotos: false
                    )
                    #if !PRIVATE_VAULT_APP
                    if pair.autoSaveToPhotosApp,
                       PhotoLibraryImporter.isSupportedMedia(pathOrName: loc.name),
                       !PhotoLibraryImporter.assetExists(localIdentifier: prevAssetId) {
                        plan.append(.importExistingToPhotos(loc, rem))
                    }
                    #endif
                    continue
                }

                let localChanged: Bool
                let remoteChanged: Bool
                if let base = base {
                    localChanged = (loc.size != base.size) || !Self.isSameModifiedTime(loc.modifiedDate, base.localModified)
                    remoteChanged = (rem.size != base.size) || !Self.isSameModifiedTime(remDate, base.remoteModified)
                } else {
                    localChanged = true
                    remoteChanged = true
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
                            if loc.modifiedDate > remDate.addingTimeInterval(2.5) {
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
                            // File was intentionally offloaded to Apple Photos to save disk space
                            let remoteAlsoUpdated = (rem.size != base.size) || !Self.isSameModifiedTime(remDate, base.remoteModified)
                            if remoteAlsoUpdated {
                                plan.append(.download(rem))
                            }
                        } else {
                            // Existed at last sync, now deleted on iPad
                            let remoteAlsoUpdated = (rem.size != base.size) || !Self.isSameModifiedTime(remDate, base.remoteModified)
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
                manifest.entries.removeValue(forKey: relPath)
            }
        }

        self.totalSteps = plan.count
        self.completedSteps = 0

        if plan.isEmpty {
            manifest.updatedAt = Date()
            try? manifest.save()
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
                errorCount: 0,
                bytesDownloaded: 0,
                bytesUploaded: 0,
                succeeded: true,
                summaryMessage: "Mọi tệp đều đã đồng bộ mới nhất (\(localMap.count) tệp).",
                events: []
            )
        }

        var opsSinceManifestSave = 0
        var quotaStopped = false

        for op in plan {
            if Task.isCancelled { break }

            switch op {
            case .download(let rem):
                let destURL = Self.localURL(root: localRoot, relativePath: rem.relativePath)
                let existingSize = localMap[rem.relativePath]?.size ?? 0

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
                    self.completedSteps += 1
                    continue
                }

                self.statusMessage = "Đang tải về: \(rem.name)"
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

                    if pair.privacyMode == .privateVault {
                        try VaultCryptoService.shared.encryptFileInPlace(at: destURL, preservingModifiedDate: finalLocalDate)
                    }

                    var importedAssetId: String? = manifest.entries[rem.relativePath]?.photoAssetId
                    var wasOffloaded = false

                    #if !PRIVATE_VAULT_APP
                    if pair.autoSaveToPhotosApp && PhotoLibraryImporter.isSupportedMedia(pathOrName: destURL.lastPathComponent) {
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
                self.statusMessage = "Đang đưa vào Ảnh: \(loc.name)"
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
                self.statusMessage = "Đang đẩy lên: \(loc.name)"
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
                self.statusMessage = "Xử lý xung đột: \(loc.name)"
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
                self.statusMessage = "Xoá tệp cục bộ: \(loc.name)"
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
                self.statusMessage = "Xoá trên nguồn: \(rem.name)"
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

            self.completedSteps += 1
            opsSinceManifestSave += 1
            if opsSinceManifestSave >= 10 {
                manifest.updatedAt = Date()
                try? manifest.save()
                opsSinceManifestSave = 0
            }
        }

        manifest.updatedAt = Date()
        try? manifest.save()

        let succeeded = (errorCount == 0) && !Task.isCancelled
        var summaryParts: [String] = []
        if downloadedCount > 0 { summaryParts.append("Tải về \(downloadedCount)") }
        if photosImportedCount > 0 { summaryParts.append("Đưa vào Ảnh \(photosImportedCount)") }
        if uploadedCount > 0 { summaryParts.append("Đẩy lên \(uploadedCount)") }
        if deletedCount > 0 { summaryParts.append("Xoá \(deletedCount)") }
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
            deletedCount: deletedCount,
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

    nonisolated static func scanLocalDirectory(
        rootURL: URL,
        isPrivateVault: Bool = false,
        ignoreSystemJunk: Bool,
        allowedTopSubfolders: Set<String>? = nil
    ) -> [String: LocalFileEntry] {
        var map: [String: LocalFileEntry] = [:]
        let standardizedRoot = rootURL.standardizedFileURL.path
        guard let enumerator = FileManager.default.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
            options: []
        ) else {
            return map
        }

        for case let itemURL as URL in enumerator {
            let name = itemURL.lastPathComponent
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

            let fullPath = itemURL.standardizedFileURL.path
            guard fullPath.hasPrefix(standardizedRoot) else { continue }
            var rel = String(fullPath.dropFirst(standardizedRoot.count))
            rel = RemoteItem.normalizeRelativePath(rel)
            guard !rel.isEmpty else { continue }

            if let allowedTop = allowedTopSubfolders {
                guard let firstSeg = rel.split(separator: "/").first.map(String.init),
                      allowedTop.contains(firstSeg) else {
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
