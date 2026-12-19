import Foundation
import Photos
import UIKit

enum PhotoMediaKind: Sendable {
    case image
    case video
}

enum PhotoImportError: LocalizedError {
    case unsupportedFormat
    case permissionDenied
    case creationFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat:
            return "Định dạng tệp không phải ảnh hoặc video hỗ trợ bởi thư viện Ảnh."
        case .permissionDenied:
            return "Chưa cấp quyền truy cập ứng dụng Ảnh. Vui lòng vào Cài đặt iPad -> Quyền riêng tư -> Ảnh -> iPadSync -> chọn Tất cả ảnh."
        case .creationFailed(let name):
            return "Không lưu được '\(name)' vào ứng dụng Ảnh."
        }
    }
}

actor PhotoLibraryImporter {
    static let shared = PhotoLibraryImporter()

    private var albumIdCache: [String: String] = [:]

    private static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "webp", "gif", "bmp", "tif", "tiff"
    ]

    private static let videoExtensions: Set<String> = [
        "mp4", "mov", "m4v"
    ]

    nonisolated static func mediaKind(for url: URL) -> PhotoMediaKind? {
        let ext = url.pathExtension.lowercased()
        if imageExtensions.contains(ext) { return .image }
        if videoExtensions.contains(ext) { return .video }
        return nil
    }

    nonisolated static func isSupportedMedia(pathOrName: String) -> Bool {
        let ext = (pathOrName as NSString).pathExtension.lowercased()
        return imageExtensions.contains(ext) || videoExtensions.contains(ext)
    }

    nonisolated static func albumTitle(for relativePath: String, fallbackPairTitle: String) -> String {
        let comps = RemoteItem.normalizeRelativePath(relativePath)
            .split(separator: "/")
            .dropLast()
            .map(String.init)
        if let leafSubfolder = comps.last, !leafSubfolder.isEmpty {
            return leafSubfolder
        }
        let trimmed = fallbackPairTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "iPadSync" : trimmed
    }

    nonisolated static func ensureReadWriteAccess() async -> PHAuthorizationStatus {
        let current = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if current == .notDetermined {
            return await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        return current
    }

    nonisolated static func assetExists(localIdentifier: String?) -> Bool {
        guard let id = localIdentifier, !id.isEmpty else { return false }
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else { return false }
        let result = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil)
        return result.count > 0
    }

    func importMedia(at fileURL: URL, albumTitle: String) async throws -> String {
        guard let kind = Self.mediaKind(for: fileURL) else {
            throw PhotoImportError.unsupportedFormat
        }

        let status = await Self.ensureReadWriteAccess()
        guard status == .authorized || status == .limited else {
            throw PhotoImportError.permissionDenied
        }

        let albumId: String?
        if status == .authorized {
            albumId = await resolveOrCreateAlbum(titled: albumTitle)
        } else {
            albumId = nil
        }

        do {
            return try await performFileURLImport(fileURL: fileURL, kind: kind, albumId: albumId)
        } catch {
            // Fallback for WebP or non-standard image headers: decode via UIImage and save
            if kind == .image, let image = UIImage(contentsOfFile: fileURL.path) {
                return try await performUIImageFallbackImport(image: image, fileName: fileURL.lastPathComponent, albumId: albumId)
            }
            throw error
        }
    }

    private func resolveOrCreateAlbum(titled title: String) async -> String? {
        if let cached = albumIdCache[title] {
            let check = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [cached], options: nil)
            if check.count > 0 {
                return cached
            }
            albumIdCache.removeValue(forKey: title)
        }

        let fetchOpts = PHFetchOptions()
        fetchOpts.predicate = NSPredicate(format: "title = %@", title)
        let existing = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: fetchOpts)
        if let first = existing.firstObject {
            let id = first.localIdentifier
            albumIdCache[title] = id
            return id
        }

        let createdId: String? = await withCheckedContinuation { continuation in
            var placeholderId: String? = nil
            PHPhotoLibrary.shared().performChanges({
                let req = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
                placeholderId = req.placeholderForCreatedAssetCollection.localIdentifier
            }, completionHandler: { success, _ in
                continuation.resume(returning: success ? placeholderId : nil)
            })
        }

        if let id = createdId {
            albumIdCache[title] = id
        }
        return createdId
    }

    private func performFileURLImport(fileURL: URL, kind: PhotoMediaKind, albumId: String?) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            var createdId: String? = nil
            PHPhotoLibrary.shared().performChanges({
                let req: PHAssetCreationRequest?
                switch kind {
                case .image:
                    req = PHAssetCreationRequest.creationRequestForAssetFromImage(atFileURL: fileURL)
                case .video:
                    req = PHAssetCreationRequest.creationRequestForAssetFromVideo(atFileURL: fileURL)
                }

                guard let placeholder = req?.placeholderForCreatedAsset else {
                    return
                }
                createdId = placeholder.localIdentifier

                if let albumId = albumId,
                   let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [albumId], options: nil).firstObject,
                   let albumReq = PHAssetCollectionChangeRequest(for: album) {
                    albumReq.addAssets(NSArray(object: placeholder))
                }
            }, completionHandler: { success, error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else if success, let id = createdId {
                    continuation.resume(returning: id)
                } else {
                    continuation.resume(throwing: PhotoImportError.creationFailed(fileURL.lastPathComponent))
                }
            })
        }
    }

    private func performUIImageFallbackImport(image: UIImage, fileName: String, albumId: String?) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            var createdId: String? = nil
            PHPhotoLibrary.shared().performChanges({
                let req = PHAssetCreationRequest.creationRequestForAsset(from: image)
                guard let placeholder = req.placeholderForCreatedAsset else {
                    return
                }
                createdId = placeholder.localIdentifier

                if let albumId = albumId,
                   let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [albumId], options: nil).firstObject,
                   let albumReq = PHAssetCollectionChangeRequest(for: album) {
                    albumReq.addAssets(NSArray(object: placeholder))
                }
            }, completionHandler: { success, error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else if success, let id = createdId {
                    continuation.resume(returning: id)
                } else {
                    continuation.resume(throwing: PhotoImportError.creationFailed(fileName))
                }
            })
        }
    }
}
