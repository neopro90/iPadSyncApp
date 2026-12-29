import Foundation
import AVFoundation
import UniformTypeIdentifiers
import ObjectiveC

/// Serves AES-256-GCM chunk-encrypted Private Vault videos directly to AVPlayer & AVAssetImageGenerator
/// via random-access byte-range decryption — eliminating full-file temp decryption delays.
final class VaultEncryptedVideoResourceLoader: NSObject, AVAssetResourceLoaderDelegate {
    private static var associatedLoaderKey: UInt8 = 0
    private static let customScheme = "r3pvault"

    private let sourceURL: URL
    private let contentLength: Int64
    private let contentTypeIdentifier: String
    private let queue = DispatchQueue(label: "com.r3p.ipadsync.vaultvideoloader", qos: .userInitiated)

    init(sourceURL: URL) {
        self.sourceURL = sourceURL
        self.contentLength = VaultCryptoService.shared.logicalPlaintextSize(of: sourceURL)
        let ext = sourceURL.pathExtension.lowercased()
        if let utType = UTType(filenameExtension: ext), utType.conforms(to: .movie) || utType.conforms(to: .video) {
            self.contentTypeIdentifier = utType.identifier
        } else if ext == "mov" {
            self.contentTypeIdentifier = UTType.quickTimeMovie.identifier
        } else {
            self.contentTypeIdentifier = UTType.mpeg4Movie.identifier
        }
        super.init()
    }

    static func makeAsset(for url: URL, preciseTiming: Bool = false) -> AVURLAsset {
        if !VaultCryptoService.shared.isEncryptedFile(at: url) {
            return AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: preciseTiming])
        }

        var comps = URLComponents()
        comps.scheme = customScheme
        comps.host = "vault"
        let encodedPath = url.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? url.path
        comps.path = encodedPath.hasPrefix("/") ? encodedPath : "/" + encodedPath
        let virtualURL = comps.url ?? URL(string: "\(customScheme)://vault/video.\(url.pathExtension)")!

        let asset = AVURLAsset(url: virtualURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: preciseTiming])
        let loader = VaultEncryptedVideoResourceLoader(sourceURL: url)
        asset.resourceLoader.setDelegate(loader, queue: loader.queue)
        objc_setAssociatedObject(asset, &associatedLoaderKey, loader, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return asset
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        if let infoReq = loadingRequest.contentInformationRequest {
            infoReq.contentType = contentTypeIdentifier
            infoReq.contentLength = contentLength
            infoReq.isByteRangeAccessSupported = true
        }

        if let dataReq = loadingRequest.dataRequest {
            let startOffset = dataReq.currentOffset
            let requestedLen = dataReq.requestedLength
            let remaining = max(0, Int(min(Int64(requestedLen), contentLength - startOffset)))

            if remaining == 0 {
                loadingRequest.finishLoading()
                return true
            }

            do {
                let sliceSize = 512 * 1024 // 512 KB progressive response chunks
                var cursor = startOffset
                var left = remaining
                while left > 0 {
                    if loadingRequest.isCancelled {
                        return true
                    }
                    let step = min(sliceSize, left)
                    let chunk = try VaultCryptoService.shared.readPlaintextRange(
                        from: sourceURL,
                        offset: cursor,
                        length: step
                    )
                    if chunk.isEmpty { break }
                    dataReq.respond(with: chunk)
                    cursor += Int64(chunk.count)
                    left -= chunk.count
                    if chunk.count < step { break }
                }
                loadingRequest.finishLoading()
            } catch {
                loadingRequest.finishLoading(with: error)
            }
            return true
        }

        loadingRequest.finishLoading()
        return true
    }
}
