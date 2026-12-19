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

    private let memoryCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 450
        return c
    }()

    private var durationCache: [String: String] = [:]

    func thumbnail(for item: VaultMediaItem, maxPixelSize: CGFloat = 380) async -> UIImage? {
        let cacheKey = "\(item.storageKey)_\(Int(item.modifiedDate.timeIntervalSince1970))"
        if let mem = memoryCache.object(forKey: cacheKey as NSString) {
            return mem
        }

        let diskURL = diskCacheURL(for: cacheKey)
        if FileManager.default.fileExists(atPath: diskURL.path),
           let data = try? Data(contentsOf: diskURL),
           let diskImg = UIImage(data: data) {
            memoryCache.setObject(diskImg, forKey: cacheKey as NSString)
            return diskImg
        }

        let generated: UIImage?
        if item.isVideo {
            generated = generateVideoThumbnail(url: item.url, maxPixelSize: maxPixelSize)
        } else {
            generated = generateImageThumbnail(url: item.url, maxPixelSize: maxPixelSize)
        }

        if let img = generated {
            memoryCache.setObject(img, forKey: cacheKey as NSString)
            if let jpg = img.jpegData(compressionQuality: 0.78) {
                try? jpg.write(to: diskURL, options: .atomic)
            }
        }
        return generated
    }

    func videoDurationText(for item: VaultMediaItem) async -> String? {
        guard item.isVideo else { return nil }
        if let cached = durationCache[item.storageKey] {
            return cached
        }
        let asset = AVURLAsset(url: item.url)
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

    private func diskCacheURL(for key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8))
        let hex = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return VaultStorageConfig.thumbnailCacheDirectoryURL().appendingPathComponent("\(hex).jpg")
    }

    private func generateImageThumbnail(url: URL, maxPixelSize: CGFloat) -> UIImage? {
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
        // Fallback for formats not handled by CGImageSource thumbnailer
        guard let full = UIImage(contentsOfFile: url.path) else { return nil }
        let size = full.size
        guard size.width > 0 && size.height > 0 else { return full }
        let scale = min(1.0, maxPixelSize / max(size.width, size.height))
        let targetSize = CGSize(width: max(1, size.width * scale), height: max(1, size.height * scale))
        let renderer = UIGraphicsImageRenderer(size: targetSize)
        return renderer.image { _ in
            full.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }

    private func generateVideoThumbnail(url: URL, maxPixelSize: CGFloat) -> UIImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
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

    @Published private(set) var allItems: [VaultMediaItem] = []
    @Published private(set) var albums: [VaultAlbum] = []
    @Published private(set) var favoriteKeys: Set<String> = []
    @Published private(set) var isScanning: Bool = false

    @Published var sortOrder: GallerySortOrder = .newestFirst {
        didSet { rebuildSortedCollections(rawItems: rawScannedItems) }
    }

    private var rawScannedItems: [VaultMediaItem] = []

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
        let privRoot = VaultStorageConfig.privateVaultFoldersRootURL()
        let pubRoot = VaultStorageConfig.publicDocumentsRootURL()

        Task.detached(priority: .userInitiated) {
            var collected: [VaultMediaItem] = []
            collected.append(contentsOf: Self.scanMediaRoot(rootURL: privRoot, isPrivate: true))
            collected.append(contentsOf: Self.scanMediaRoot(rootURL: pubRoot, isPrivate: false))

            await MainActor.run {
                self.rawScannedItems = collected
                self.rebuildSortedCollections(rawItems: collected)
                self.isScanning = false
            }
        }
    }

    private func rebuildSortedCollections(rawItems: [VaultMediaItem]) {
        let sorted: [VaultMediaItem]
        switch sortOrder {
        case .newestFirst:
            sorted = rawItems.sorted { a, b in
                if a.modifiedDate != b.modifiedDate {
                    return a.modifiedDate > b.modifiedDate
                }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        case .nameAZ:
            sorted = rawItems.sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }
        self.allItems = sorted

        var grouped: [String: (title: String, isPrivate: Bool, items: [VaultMediaItem])] = [:]
        for item in sorted {
            let key = "\(item.isPrivateVault ? "priv" : "pub")::\(item.albumName)"
            if var existing = grouped[key] {
                existing.items.append(item)
                grouped[key] = existing
            } else {
                grouped[key] = (item.albumName, item.isPrivateVault, [item])
            }
        }

        self.albums = grouped.values
            .map { VaultAlbum(title: $0.title, isPrivate: $0.isPrivate, items: $0.items) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    nonisolated private static func scanMediaRoot(rootURL: URL, isPrivate: Bool) -> [VaultMediaItem] {
        var list: [VaultMediaItem] = []
        let stdRoot = rootURL.standardizedFileURL.path
        guard let enumerator = FileManager.default.enumerator(
            at: rootURL,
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

            let fullPath = fileURL.standardizedFileURL.path
            guard fullPath.hasPrefix(stdRoot) else { continue }
            let rel = RemoteItem.normalizeRelativePath(String(fullPath.dropFirst(stdRoot.count)))
            let parts = rel.split(separator: "/").map(String.init)
            let folderParts = parts.dropLast()
            let albumTitle = folderParts.last ?? (isPrivate ? "Kho Riêng Tư" : "Thư mục Chung")
            let storageKey = "\(isPrivate ? "private" : "public")/\(rel)"

            list.append(
                VaultMediaItem(
                    storageKey: storageKey,
                    name: fileURL.lastPathComponent,
                    albumName: albumTitle,
                    url: fileURL,
                    isVideo: isVid,
                    isPrivateVault: isPrivate,
                    size: Int64(vals.fileSize ?? 0),
                    modifiedDate: vals.contentModificationDate ?? Date()
                )
            )
        }
        return list
    }

    // MARK: - Favorites & Item Operations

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

    var favoriteItems: [VaultMediaItem] {
        allItems.filter { favoriteKeys.contains($0.storageKey) }
    }

    func deleteItems(_ targets: [VaultMediaItem]) {
        let keysToRemove = Set(targets.map(\.storageKey))
        for item in targets {
            try? FileManager.default.removeItem(at: item.url)
            favoriteKeys.remove(item.storageKey)
        }
        saveFavorites()
        rawScannedItems.removeAll { keysToRemove.contains($0.storageKey) }
        rebuildSortedCollections(rawItems: rawScannedItems)
        StorageQuotaManager.shared.refresh()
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
