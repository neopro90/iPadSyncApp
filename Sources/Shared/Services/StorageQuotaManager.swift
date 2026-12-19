import Foundation
import Combine

@MainActor
final class StorageQuotaManager: ObservableObject {
    static let shared = StorageQuotaManager()

    private static let reserveGBKey = "ipadsync_min_free_reserve_gb"

    @Published var totalCapacityBytes: Int64 = 0
    @Published var availableBytes: Int64 = 0
    @Published var appSyncedBytes: Int64 = 0
    @Published var publicSyncedBytes: Int64 = 0
    @Published var privateSyncedBytes: Int64 = 0

    func syncedBytes(for mode: SyncPrivacyMode) -> Int64 {
        mode == .privateVault ? privateSyncedBytes : publicSyncedBytes
    }

    /// Minimum free storage (in GB) to preserve on the iPad. Defaults to 1.5 GB for safety on 32 GB iPads.
    @Published var minimumFreeReserveGB: Double {
        didSet {
            UserDefaults.standard.set(minimumFreeReserveGB, forKey: Self.reserveGBKey)
        }
    }

    private init() {
        let saved = UserDefaults.standard.object(forKey: Self.reserveGBKey) as? Double
        self.minimumFreeReserveGB = saved ?? 1.5
        refresh()
    }

    var minimumFreeReserveBytes: Int64 {
        Int64(minimumFreeReserveGB * 1_073_741_824.0)
    }

    var usedDeviceBytes: Int64 {
        max(0, totalCapacityBytes - availableBytes)
    }

    var usageFraction: Double {
        guard totalCapacityBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(usedDeviceBytes) / Double(totalCapacityBytes)))
    }

    func refresh() {
        let docsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]

        if let values = try? docsURL.resourceValues(forKeys: [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ]) {
            if let total = values.volumeTotalCapacity {
                totalCapacityBytes = Int64(total)
            }
            if let availImportant = values.volumeAvailableCapacityForImportantUsage, availImportant > 0 {
                availableBytes = availImportant
            } else if let avail = values.volumeAvailableCapacity {
                availableBytes = Int64(avail)
            }
        } else if let fsAttrs = try? FileManager.default.attributesOfFileSystem(forPath: docsURL.path) {
            totalCapacityBytes = (fsAttrs[.systemSize] as? NSNumber)?.int64Value ?? 0
            availableBytes = (fsAttrs[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
        }

        let pubRoot = VaultStorageConfig.publicDocumentsRootURL()
        let privRoot = VaultStorageConfig.privateVaultFoldersRootURL()
        Task.detached(priority: .utility) {
            let pubSize = Self.calculateDirectorySize(at: pubRoot)
            let privSize = Self.calculateDirectorySize(at: privRoot)
            await MainActor.run {
                self.publicSyncedBytes = pubSize
                self.privateSyncedBytes = privSize
                self.appSyncedBytes = pubSize + privSize
            }
        }
    }

    nonisolated static func currentAvailableBytes() -> Int64 {
        let docsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        if let values = try? docsURL.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ]) {
            if let availImportant = values.volumeAvailableCapacityForImportantUsage, availImportant > 0 {
                return availImportant
            }
            if let avail = values.volumeAvailableCapacity {
                return Int64(avail)
            }
        }
        if let fsAttrs = try? FileManager.default.attributesOfFileSystem(forPath: docsURL.path),
           let freeNum = fsAttrs[.systemFreeSize] as? NSNumber {
            return freeNum.int64Value
        }
        return 0
    }

    nonisolated static func canSafelyDownload(
        incomingBytes: Int64,
        replacingLocalBytes: Int64,
        reserveBytes: Int64
    ) -> Bool {
        let netIncrease = max(0, incomingBytes - replacingLocalBytes)
        if netIncrease == 0 {
            return true
        }
        let freeNow = currentAvailableBytes()
        return (freeNow - netIncrease) >= reserveBytes
    }

    nonisolated static func calculateDirectorySize(at rootURL: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               vals.isRegularFile == true {
                total += Int64(vals.fileSize ?? 0)
            }
        }
        return total
    }

    nonisolated static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}
