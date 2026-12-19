import Foundation
import UIKit

struct GitHubReleaseAsset: Decodable, Identifiable, Sendable {
    var id: Int
    let name: String
    let size: Int64
    let browser_download_url: String
}

struct GitHubReleaseInfo: Decodable, Sendable {
    let tag_name: String
    let name: String?
    let body: String?
    let html_url: String
    let published_at: String?
    let assets: [GitHubReleaseAsset]
}

@MainActor
final class GitHubUpdateService: ObservableObject {
    static let shared = GitHubUpdateService()

    static let repoOwner = "neopro90"
    static let repoName = "iPadSyncApp"

    @Published private(set) var isChecking: Bool = false
    @Published private(set) var latestRelease: GitHubReleaseInfo? = nil
    @Published private(set) var matchingAsset: GitHubReleaseAsset? = nil
    @Published private(set) var hasNewerVersion: Bool = false
    @Published private(set) var lastCheckMessage: String? = nil
    @Published private(set) var isDownloadingIPA: Bool = false
    @Published private(set) var downloadedLocalIPAURL: URL? = nil

    private init() {}

    var currentVersionString: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
    }

    var latestVersionString: String {
        guard let tag = latestRelease?.tag_name else { return currentVersionString }
        return Self.cleanVersionTag(tag)
    }

    static func cleanVersionTag(_ tag: String) -> String {
        var s = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasPrefix("v") {
            s = String(s.dropFirst())
        }
        // Allow tags like "v1.2.0" or "private-v1.0.0"
        if let range = s.range(of: #"[0-9]+\.[0-9]+(\.[0-9]+)?"#, options: .regularExpression) {
            return String(s[range])
        }
        return s
    }

    static func isRemoteVersion(_ remote: String, newerThan current: String) -> Bool {
        let rParts = cleanVersionTag(remote).split(separator: ".").compactMap { Int($0) }
        let cParts = cleanVersionTag(current).split(separator: ".").compactMap { Int($0) }
        let count = max(rParts.count, cParts.count)
        for i in 0..<count {
            let rv = i < rParts.count ? rParts[i] : 0
            let cv = i < cParts.count ? cParts[i] : 0
            if rv > cv { return true }
            if rv < cv { return false }
        }
        return false
    }

    func checkForUpdates() async {
        isChecking = true
        lastCheckMessage = nil
        defer { isChecking = false }

        let urlString = "https://api.github.com/repos/\(Self.repoOwner)/\(Self.repoName)/releases/latest"
        guard let url = URL(string: urlString) else { return }

        var req = URLRequest(url: url)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.cachePolicy = .reloadIgnoringLocalCacheData

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                lastCheckMessage = "Không truy cập được GitHub Releases. Vui lòng kiểm tra kết nối mạng."
                return
            }

            let release = try JSONDecoder().decode(GitHubReleaseInfo.self, from: data)
            self.latestRelease = release

            let targetAssetName = VaultStorageConfig.githubAssetName.lowercased()
            let foundAsset = release.assets.first { $0.name.lowercased() == targetAssetName }
                ?? release.assets.first { $0.name.lowercased().hasSuffix(".ipa") }
            self.matchingAsset = foundAsset

            let isNewer = Self.isRemoteVersion(release.tag_name, newerThan: currentVersionString)
            self.hasNewerVersion = isNewer

            if isNewer {
                if foundAsset != nil {
                    lastCheckMessage = "Phát hiện bản cập nhật mới v\(Self.cleanVersionTag(release.tag_name)) trên GitHub!"
                } else {
                    lastCheckMessage = "Có bản phát hành v\(Self.cleanVersionTag(release.tag_name)) mới nhưng chưa đính kèm file \(VaultStorageConfig.githubAssetName)."
                }
            } else {
                lastCheckMessage = "Bạn đang dùng phiên bản mới nhất (v\(currentVersionString))."
            }
        } catch {
            lastCheckMessage = "Lỗi kiểm tra cập nhật: \(error.localizedDescription)"
        }
    }

    // MARK: - Direct On-Device Sideloader Deep Links (SideStore / AltStore / TrollStore)

    func canOpenScheme(_ scheme: String) -> Bool {
        guard let url = URL(string: "\(scheme)://") else { return false }
        return UIApplication.shared.canOpenURL(url)
    }

    var supportsTrollStore: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion <= 17
    }

    func installViaSideStore() {
        guard canOpenScheme("sidestore") else {
            lastCheckMessage = "iPad của bạn chưa cài ứng dụng SideStore. Trên iPadOS 18, bạn có thể cài thêm SideStore.ipa 1 lần qua Sideloadly để tự cập nhật trực tiếp trên iPad, hoặc chạy CapNhat_Tu_GitHub.bat trên máy tính."
            return
        }
        guard let ipaURL = matchingAsset?.browser_download_url,
              let encoded = ipaURL.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let deepLink = URL(string: "sidestore://install?url=\(encoded)") else { return }
        UIApplication.shared.open(deepLink)
    }

    func installViaAltStore() {
        guard canOpenScheme("altstore") else {
            lastCheckMessage = "iPad của bạn chưa cài AltStore. Vui lòng dùng SideStore hoặc cập nhật qua Sideloadly trên máy tính."
            return
        }
        guard let ipaURL = matchingAsset?.browser_download_url,
              let encoded = ipaURL.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let deepLink = URL(string: "altstore://install?url=\(encoded)") else { return }
        UIApplication.shared.open(deepLink)
    }

    func installViaTrollStore() {
        guard canOpenScheme("apple-magnifier") else {
            lastCheckMessage = "Thiết bị này không có TrollStore."
            return
        }
        guard let ipaURL = matchingAsset?.browser_download_url,
              let encoded = ipaURL.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let deepLink = URL(string: "apple-magnifier://install?url=\(encoded)") else { return }
        UIApplication.shared.open(deepLink)
    }

    func openGitHubReleaseInSafari() {
        let target = matchingAsset?.browser_download_url ?? latestRelease?.html_url ?? "https://github.com/\(Self.repoOwner)/\(Self.repoName)/releases"
        if let url = URL(string: target) {
            UIApplication.shared.open(url)
        }
    }

    func downloadIPAToDevice() async {
        guard let asset = matchingAsset,
              let url = URL(string: asset.browser_download_url) else { return }
        isDownloadingIPA = true
        defer { isDownloadingIPA = false }

        do {
            let (tempURL, resp) = try await URLSession.shared.download(from: url)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                lastCheckMessage = "Tải file .ipa thất bại."
                return
            }
            let destDir = FileManager.default.temporaryDirectory
            let destURL = destDir.appendingPathComponent(asset.name)
            if FileManager.default.fileExists(atPath: destURL.path) {
                try? FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.moveItem(at: tempURL, to: destURL)
            self.downloadedLocalIPAURL = destURL
            self.lastCheckMessage = "Đã tải xong \(asset.name) (\(StorageQuotaManager.formatBytes(asset.size))). Bấm 'Mở / Chia sẻ file .ipa' bên dưới để chuyển sang ứng dụng cài đặt."
        } catch {
            lastCheckMessage = "Lỗi tải .ipa: \(error.localizedDescription)"
        }
    }
}
