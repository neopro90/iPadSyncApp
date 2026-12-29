import Foundation
import UIKit
import ImageIO
import AVFoundation
import CryptoKit

struct VaultMediaItem: Identifiable, Equatable, Hashable, Sendable {
    var id: String { storageKey }
    let storageKey: String
    let name: String
    let albumName: String
    let url: URL
    let isVideo: Bool
    let isPrivateVault: Bool
    let size: Int64
    let modifiedDate: Date
}

struct VaultAlbum: Identifiable, Equatable, Sendable {
    var id: String { "\(isPrivate ? "priv" : "pub")::\(title)" }
    let title: String
    let isPrivate: Bool
    let items: [VaultMediaItem]

    var coverItem: VaultMediaItem? {
        items.first
    }
}

enum GalleryMediaFilter: String, CaseIterable, Identifiable {
    case all = "Tất cả"
    case photos = "Ảnh"
    case videos = "Video"

    var id: String { rawValue }
}

enum GallerySortOrder: String, CaseIterable, Identifiable {
    case newestFirst = "Mới nhất"
    case nameAZ = "Tên A → Z"

    var id: String { rawValue }
}

actor VaultThumbnailCache {
    static let shared = VaultThumbnailCache()

    private let publicMemoryCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 400
        return c
    }()

    /// RAM-only cache for decrypted private thumbnails — NEVER persisted unencrypted to disk, purged immediately on Private tab lock!
    private let privateMemoryCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 300
        return c
    }()

    private var durationCache: [String: String] = [:]

    func purgePrivateMemoryCache() {
        privateMemoryCache.removeAllObjects()
    }

    func purgePublicMemoryCache() {
        publicMemoryCache.removeAllObjects()
    }

    func invalidateThumbnail(for item: VaultMediaItem) {
        let prefix = "\(item.storageKey)_"
        // Clear memory caches & remove matching disk cache if public
        if item.isPrivateVault {
            privateMemoryCache.removeAllObjects()
        } else {
            publicMemoryCache.removeAllObjects()
            let cacheKey = "\(prefix)\(Int(item.modifiedDate.timeIntervalSince1970))"
            let diskURL = diskCacheURL(for: cacheKey)
            if FileManager.default.fileExists(atPath: diskURL.path) {
                try? FileManager.default.removeItem(at: diskURL)
            }
        }
    }

    func thumbnail(for item: VaultMediaItem, maxPixelSize: CGFloat = 380) async -> UIImage? {
        let cacheKey = "\(item.storageKey)_\(Int(item.modifiedDate.timeIntervalSince1970))"

        if item.isPrivateVault {
            if let mem = privateMemoryCache.object(forKey: cacheKey as NSString) {
                return mem
            }
            // Check encrypted disk cache (AES-256-GCM) so Private thumbnails never touch disk in plaintext
            let encDiskURL = encryptedDiskCacheURL(for: cacheKey)
            if FileManager.default.fileExists(atPath: encDiskURL.path),
               let encData = try? Data(contentsOf: encDiskURL),
               let plainData = try? VaultCryptoService.shared.decryptDataInMemory(encData),
               let diskImg = UIImage(data: plainData) {
                privateMemoryCache.setObject(diskImg, forKey: cacheKey as NSString)
                return diskImg
            }
            let generated = generatePrivateThumbnailInRAM(item: item, maxPixelSize: maxPixelSize)
            if let img = generated {
                privateMemoryCache.setObject(img, forKey: cacheKey as NSString)
                if let jpg = img.jpegData(compressionQuality: 0.78),
                   let enc = try? VaultCryptoService.shared.encryptDataInMemory(jpg) {
                    try? enc.write(to: encDiskURL, options: .atomic)
                }
            }
            return generated
        } else {
            if let mem = publicMemoryCache.object(forKey: cacheKey as NSString) {
                return mem
            }
            let diskURL = diskCacheURL(for: cacheKey)
            if FileManager.default.fileExists(atPath: diskURL.path),
               let data = try? Data(contentsOf: diskURL),
               let diskImg = UIImage(data: data) {
                publicMemoryCache.setObject(diskImg, forKey: cacheKey as NSString)
                return diskImg
            }
            let generated: UIImage?
            if item.isVideo {
                generated = generateVideoThumbnail(url: item.url, maxPixelSize: maxPixelSize)
            } else {
                generated = generateImageThumbnailFromURL(url: item.url, maxPixelSize: maxPixelSize)
            }
            if let img = generated {
                publicMemoryCache.setObject(img, forKey: cacheKey as NSString)
                if let jpg = img.jpegData(compressionQuality: 0.78) {
                    try? jpg.write(to: diskURL, options: .atomic)
                }
            }
            return generated
        }
    }

    func videoDurationText(for item: VaultMediaItem) async -> String? {
        guard item.isVideo else { return nil }
        if let cached = durationCache[item.storageKey] {
            return cached
        }

        let asset: AVURLAsset
        if item.isPrivateVault && VaultCryptoService.shared.isEncryptedFile(at: item.url) {
            asset = VaultEncryptedVideoResourceLoader.makeAsset(for: item.url, preciseTiming: false)
        } else {
            asset = AVURLAsset(url: item.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
        }
        let seconds = CMTimeGetSeconds(asset.duration)
        guard seconds.isFinite && seconds > 0 else { return nil }
        let total = Int(round(seconds))
        let mins = total / 60
        let secs = total % 60
        let formatted = total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, secs)
            : String(format: "%02d:%02d", mins, secs)
        durationCache[item.storageKey] = formatted
        return formatted
    }

    private func generatePrivateThumbnailInRAM(item: VaultMediaItem, maxPixelSize: CGFloat) -> UIImage? {
        if item.isVideo {
            if VaultCryptoService.shared.isEncryptedFile(at: item.url) {
                let asset = VaultEncryptedVideoResourceLoader.makeAsset(for: item.url, preciseTiming: false)
                return generateVideoThumbnailFromAsset(asset, storageKey: item.storageKey, maxPixelSize: maxPixelSize)
            }
            return generateVideoThumbnail(url: item.url, storageKey: item.storageKey, maxPixelSize: maxPixelSize)
        } else {
            guard let plainData = try? VaultCryptoService.shared.decryptFileToMemory(at: item.url) else {
                return nil
            }
            let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
            if let source = CGImageSourceCreateWithData(plainData as CFData, srcOpts as CFDictionary) {
                let thumbOpts: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
                ]
                if let cgImg = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary) {
                    return UIImage(cgImage: cgImg)
                }
            }
            guard let full = UIImage(data: plainData) else { return nil }
            return downsampleUIImage(full, maxPixelSize: maxPixelSize)
        }
    }

    private func diskCacheURL(for key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8))
        let hex = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return VaultStorageConfig.thumbnailCacheDirectoryURL().appendingPathComponent("\(hex).jpg")
    }

    private func encryptedDiskCacheURL(for key: String) -> URL {
        let digest = SHA256.hash(data: Data(("priv_" + key).utf8))
        let hex = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return VaultStorageConfig.thumbnailCacheDirectoryURL().appendingPathComponent("\(hex).enc")
    }

    private func generateImageThumbnailFromURL(url: URL, maxPixelSize: CGFloat) -> UIImage? {
        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        if let source = CGImageSourceCreateWithURL(url as CFURL, srcOpts as CFDictionary) {
            let thumbOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
            ]
            if let cgImg = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary) {
                return UIImage(cgImage: cgImg)
            }
        }
        guard let full = UIImage(contentsOfFile: url.path) else { return nil }
        return downsampleUIImage(full, maxPixelSize: maxPixelSize)
    }

    private func downsampleUIImage(_ full: UIImage, maxPixelSize: CGFloat) -> UIImage {
        let size = full.size
        guard size.width > 0 && size.height > 0 else { return full }
        let scale = min(1.0, maxPixelSize / max(size.width, size.height))
        let targetSize = CGSize(width: max(1, size.width * scale), height: max(1, size.height * scale))
        let renderer = UIGraphicsImageRenderer(size: targetSize)
        return renderer.image { _ in
            full.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }

    private func generateVideoThumbnail(url: URL, storageKey: String? = nil, maxPixelSize: CGFloat) -> UIImage? {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
        return generateVideoThumbnailFromAsset(asset, storageKey: storageKey, maxPixelSize: maxPixelSize)
    }

    private func generateVideoThumbnailFromAsset(_ asset: AVURLAsset, storageKey: String? = nil, maxPixelSize: CGFloat) -> UIImage? {
        if let key = storageKey, durationCache[key] == nil {
            let seconds = CMTimeGetSeconds(asset.duration)
            if seconds.isFinite && seconds > 0 {
                let total = Int(round(seconds))
                let mins = total / 60
                let secs = total % 60
                durationCache[key] = total >= 3600
                    ? String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, secs)
                    : String(format: "%02d:%02d", mins, secs)
            }
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity
        let time = CMTime(seconds: 0.5, preferredTimescale: 600)
        if let cgImg = try? generator.copyCGImage(at: time, actualTime: nil) {
            return UIImage(cgImage: cgImg)
        }
        if let cgImg0 = try? generator.copyCGImage(at: .zero, actualTime: nil) {
            return UIImage(cgImage: cgImg0)
        }
        return nil
    }
}

@MainActor
final class MediaGalleryIndexer: ObservableObject {
    static let shared = MediaGalleryIndexer()

    // Public Tab Collections
    @Published private(set) var publicItems: [VaultMediaItem] = []
    @Published private(set) var publicAlbums: [VaultAlbum] = []

    // Private Encrypted Tab Collections
    @Published private(set) var privateItems: [VaultMediaItem] = []
    @Published private(set) var privateAlbums: [VaultAlbum] = []

    @Published private(set) var favoriteKeys: Set<String> = []
    @Published private(set) var isScanning: Bool = false

    @Published var sortOrder: GallerySortOrder = .newestFirst {
        didSet {
            rebuildCollections(rawPublic: rawPublicItems, rawPrivate: rawPrivateItems)
        }
    }

    private var rawPublicItems: [VaultMediaItem] = []
    private var rawPrivateItems: [VaultMediaItem] = []

    private static let imageExts: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "webp", "gif", "bmp", "tif", "tiff"
    ]
    private static let videoExts: Set<String> = [
        "mp4", "mov", "m4v"
    ]

    private init() {
        loadFavorites()
        NotificationCenter.default.addObserver(
            forName: .iPadSyncDidFinishRun,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.reloadLibrary()
            }
        }
        reloadLibrary()
    }

    func reloadLibrary() {
        isScanning = true
        let pubRoot = VaultStorageConfig.publicDocumentsRootURL()
        let privRoot = VaultStorageConfig.privateVaultFoldersRootURL()

        Task.detached(priority: .userInitiated) {
            VaultCryptoService.shared.encryptAllUnencryptedFilesInPrivateVault()
            let pubScanned = Self.scanMediaRoot(rootURL: pubRoot, isPrivate: false)
            let privScanned = Self.scanMediaRoot(rootURL: privRoot, isPrivate: true)

            await MainActor.run {
                self.rawPublicItems = pubScanned
                self.rawPrivateItems = privScanned
                self.rebuildCollections(rawPublic: pubScanned, rawPrivate: privScanned)
                self.isScanning = false
            }
        }
    }

    private func rebuildCollections(rawPublic: [VaultMediaItem], rawPrivate: [VaultMediaItem]) {
        self.publicItems = applySort(rawPublic)
        self.publicAlbums = buildAlbums(from: self.publicItems, isPrivate: false)

        self.privateItems = applySort(rawPrivate)
        self.privateAlbums = buildAlbums(from: self.privateItems, isPrivate: true)
    }

    private func applySort(_ items: [VaultMediaItem]) -> [VaultMediaItem] {
        switch sortOrder {
        case .newestFirst:
            return items.sorted { a, b in
                if a.modifiedDate != b.modifiedDate {
                    return a.modifiedDate > b.modifiedDate
                }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        case .nameAZ:
            return items.sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }
    }

    private func buildAlbums(from sortedItems: [VaultMediaItem], isPrivate: Bool) -> [VaultAlbum] {
        var grouped: [String: [VaultMediaItem]] = [:]
        for item in sortedItems {
            grouped[item.albumName, default: []].append(item)
        }
        return grouped
            .map { VaultAlbum(title: $0.key, isPrivate: isPrivate, items: $0.value) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    nonisolated private static func scanMediaRoot(rootURL: URL, isPrivate: Bool) -> [VaultMediaItem] {
        var list: [VaultMediaItem] = []
        let resolvedRootURL = rootURL.resolvingSymlinksInPath().standardizedFileURL
        let stdRoot = resolvedRootURL.path
        let fallbackRoot = rootURL.standardizedFileURL.path
        guard let enumerator = FileManager.default.enumerator(
            at: resolvedRootURL,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return list
        }

        for case let fileURL as URL in enumerator {
            let ext = fileURL.pathExtension.lowercased()
            let isImg = imageExts.contains(ext)
            let isVid = videoExts.contains(ext)
            guard isImg || isVid else { continue }

            guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  vals.isRegularFile == true else {
                continue
            }

            let resolvedFull = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
            let rawRelative: String
            if resolvedFull.hasPrefix(stdRoot) {
                rawRelative = String(resolvedFull.dropFirst(stdRoot.count))
            } else {
                let rawFull = fileURL.standardizedFileURL.path
                guard rawFull.hasPrefix(fallbackRoot) else { continue }
                rawRelative = String(rawFull.dropFirst(fallbackRoot.count))
            }
            let rel = RemoteItem.normalizeRelativePath(rawRelative)
            let parts = rel.split(separator: "/").map(String.init)
            let folderParts = parts.dropLast()
            let albumTitle = folderParts.last ?? (isPrivate ? "Kho Riêng Tư" : "Thư viện Chung")
            let storageKey = "\(isPrivate ? "private" : "public")/\(rel)"

            let logicalSize = isPrivate
                ? VaultCryptoService.shared.logicalPlaintextSize(of: fileURL)
                : Int64(vals.fileSize ?? 0)

            list.append(
                VaultMediaItem(
                    storageKey: storageKey,
                    name: fileURL.lastPathComponent,
                    albumName: albumTitle,
                    url: fileURL,
                    isVideo: isVid,
                    isPrivateVault: isPrivate,
                    size: logicalSize,
                    modifiedDate: vals.contentModificationDate ?? Date()
                )
            )
        }
        return list
    }

    // MARK: - Favorites & Deletion

    func isFavorite(_ item: VaultMediaItem) -> Bool {
        favoriteKeys.contains(item.storageKey)
    }

    func toggleFavorite(_ item: VaultMediaItem) {
        if favoriteKeys.contains(item.storageKey) {
            favoriteKeys.remove(item.storageKey)
        } else {
            favoriteKeys.insert(item.storageKey)
        }
        saveFavorites()
    }

    func favoriteItems(isPrivate: Bool) -> [VaultMediaItem] {
        let pool = isPrivate ? privateItems : publicItems
        return pool.filter { favoriteKeys.contains($0.storageKey) }
    }

    func deleteItems(_ targets: [VaultMediaItem]) {
        let keysToRemove = Set(targets.map(\.storageKey))
        for item in targets {
            try? FileManager.default.removeItem(at: item.url)
            favoriteKeys.remove(item.storageKey)
        }
        saveFavorites()
        rawPublicItems.removeAll { keysToRemove.contains($0.storageKey) }
        rawPrivateItems.removeAll { keysToRemove.contains($0.storageKey) }
        rebuildCollections(rawPublic: rawPublicItems, rawPrivate: rawPrivateItems)
        StorageQuotaManager.shared.refresh()
    }

    /// Exports selected photos/videos (from either Public or AES-256 encrypted Private vault) directly into Apple's Photos app.
    func exportItemsToApplePhotos(_ targets: [VaultMediaItem]) async -> (imported: Int, failed: Int) {
        guard !targets.isEmpty else { return (0, 0) }
        let auth = await PhotoLibraryImporter.ensureReadWriteAccess()
        guard auth == .authorized || auth == .limited else {
            return (0, targets.count)
        }

        var imported = 0
        var failed = 0

        for item in targets {
            var sourceURL = item.url
            var tempToRemove: URL? = nil

            if item.isPrivateVault && VaultCryptoService.shared.isEncryptedFile(at: item.url) {
                if let decURL = try? VaultCryptoService.shared.decryptToEphemeralTempFile(from: item.url) {
                    sourceURL = decURL
                    tempToRemove = (decURL != item.url) ? decURL : nil
                } else {
                    failed += 1
                    continue
                }
            }

            defer {
                if let temp = tempToRemove {
                    try? FileManager.default.removeItem(at: temp)
                }
            }

            do {
                _ = try await PhotoLibraryImporter.shared.importMedia(at: sourceURL, albumTitle: item.albumName)
                imported += 1
            } catch {
                failed += 1
            }
        }

        return (imported, failed)
    }

    func clearImmediatelyAndReload(mode: SyncPrivacyMode) {
        switch mode {
        case .publicFolder:
            for item in rawPublicItems { favoriteKeys.remove(item.storageKey) }
            rawPublicItems.removeAll()
        case .privateVault:
            for item in rawPrivateItems { favoriteKeys.remove(item.storageKey) }
            rawPrivateItems.removeAll()
        }
        saveFavorites()
        rebuildCollections(rawPublic: rawPublicItems, rawPrivate: rawPrivateItems)
        reloadLibrary()
    }

    func resetToFactoryDefaults() {
        rawPublicItems.removeAll()
        rawPrivateItems.removeAll()
        publicItems.removeAll()
        privateItems.removeAll()
        publicAlbums.removeAll()
        privateAlbums.removeAll()
        favoriteKeys.removeAll()
        Task {
            await VaultThumbnailCache.shared.purgePrivateMemoryCache()
            await VaultThumbnailCache.shared.purgePublicMemoryCache()
        }
    }

    private func favoritesFileURL() -> URL? {
        try? VaultStorageConfig.appSupportMetadataDirectoryURL().appendingPathComponent("favorites_v2.json")
    }

    private func loadFavorites() {
        guard let url = favoritesFileURL(),
              let data = try? Data(contentsOf: url),
              let arr = try? JSONDecoder().decode([String].self, from: data) else {
            return
        }
        favoriteKeys = Set(arr)
    }

    private func saveFavorites() {
        guard let url = favoritesFileURL(),
              let data = try? JSONEncoder().encode(Array(favoriteKeys)) else {
            return
        }
        try? data.write(to: url, options: .atomic)
    }
}
