import Foundation
import AMSMB2

enum SMBServiceError: LocalizedError {
    case invalidServerURL
    case missingShareName
    case connectionFailed(String)
    case downloadAborted

    var errorDescription: String? {
        switch self {
        case .invalidServerURL:
            return "Địa chỉ máy chủ SMB không hợp lệ (ví dụ: 192.168.1.100)."
        case .missingShareName:
            return "Chưa chọn tên Share trên máy chủ SMB."
        case .connectionFailed(let msg):
            return "Không kết nối được SMB: \(msg)"
        case .downloadAborted:
            return "Tác vụ truyền file SMB đã bị huỷ."
        }
    }
}

final class SMBConnectedSession: @unchecked Sendable {
    let config: SMBConnectionConfig
    private let manager: SMB2Manager
    private let rootSubpath: String
    private var ensuredRemoteDirs: Set<String> = []

    init(config: SMBConnectionConfig, password: String) throws {
        guard let serverURL = config.normalizedServerURL else {
            throw SMBServiceError.invalidServerURL
        }
        guard !config.shareName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SMBServiceError.missingShareName
        }

        let credential: URLCredential
        if config.isGuest || config.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            credential = URLCredential(user: "guest", password: "", persistence: .forSession)
        } else {
            credential = URLCredential(user: config.username, password: password, persistence: .forSession)
        }

        guard let smb = SMB2Manager(url: serverURL, domain: config.domain, credential: credential) else {
            throw SMBServiceError.invalidServerURL
        }
        smb.timeout = 60.0
        self.config = config
        self.manager = smb
        self.rootSubpath = RemoteItem.normalizeRelativePath(config.remoteSubpath)
    }

    func connect() async throws {
        do {
            try await manager.connectShare(name: config.shareName, encrypted: false)
        } catch {
            throw SMBServiceError.connectionFailed(error.localizedDescription)
        }
    }

    func disconnect() async {
        try? await manager.disconnectShare(gracefully: true)
    }

    private func fullSharePath(for relativePath: String) -> String {
        let rel = RemoteItem.normalizeRelativePath(relativePath)
        if rootSubpath.isEmpty {
            return rel
        }
        if rel.isEmpty {
            return rootSubpath
        }
        return "\(rootSubpath)/\(rel)"
    }

    func ensureRootDirectoryExists() async throws {
        guard !rootSubpath.isEmpty else { return }
        try await ensureDirectoryHierarchy(fullPath: rootSubpath)
    }

    private func ensureDirectoryHierarchy(fullPath: String) async throws {
        let normalized = RemoteItem.normalizeRelativePath(fullPath)
        guard !normalized.isEmpty else { return }
        let parts = normalized.split(separator: "/").map(String.init)
        var current = ""
        for part in parts {
            current = current.isEmpty ? part : "\(current)/\(part)"
            if ensuredRemoteDirs.contains(current) {
                continue
            }
            if (try? await manager.attributesOfItem(atPath: current)) != nil {
                ensuredRemoteDirs.insert(current)
                continue
            }
            do {
                try await manager.createDirectory(atPath: current)
            } catch {
                // Ignore if directory already exists concurrently
            }
            ensuredRemoteDirs.insert(current)
        }
    }

    func ensureRemoteParentDirectory(for relativeFilePath: String) async throws {
        let normalized = RemoteItem.normalizeRelativePath(relativeFilePath)
        let comps = normalized.split(separator: "/").dropLast().map(String.init)
        let relDir = comps.joined(separator: "/")
        let targetFull = fullSharePath(for: relDir)
        try await ensureDirectoryHierarchy(fullPath: targetFull)
    }

    func ensureRemoteDirectory(relativePath: String) async throws {
        let targetFull = fullSharePath(for: relativePath)
        try await ensureDirectoryHierarchy(fullPath: targetFull)
    }

    func scanRemoteTree(ignoreSystemJunk: Bool) async throws -> [String: RemoteItem] {
        try await ensureRootDirectoryExists()
        var results: [String: RemoteItem] = [:]

        if let selectedSubs = config.selectedSubfolders, !selectedSubs.isEmpty {
            for sub in selectedSubs {
                let cleanSub = RemoteItem.normalizeRelativePath(sub)
                guard !cleanSub.isEmpty else { continue }
                let fullSubPath = fullSharePath(for: cleanSub)
                if (try? await manager.attributesOfItem(atPath: fullSubPath)) != nil {
                    ensuredRemoteDirs.insert(fullSubPath)
                    try await walkDirectory(
                        relativeDir: cleanSub,
                        ignoreSystemJunk: ignoreSystemJunk,
                        into: &results
                    )
                }
            }
        } else {
            try await walkDirectory(relativeDir: "", ignoreSystemJunk: ignoreSystemJunk, into: &results)
        }
        return results
    }

    private func walkDirectory(
        relativeDir: String,
        ignoreSystemJunk: Bool,
        into results: inout [String: RemoteItem]
    ) async throws {
        try Task.checkCancellation()
        let sharePath = fullSharePath(for: relativeDir)
        let entries = try await manager.contentsOfDirectory(atPath: sharePath, recursive: false)

        for entry in entries {
            guard let name = entry.name, !name.isEmpty, name != ".", name != ".." else {
                continue
            }
            if ignoreSystemJunk && RemoteItem.isSystemJunkFile(name: name) {
                continue
            }
            if name.hasSuffix(".ipadsync_tmp") {
                continue
            }

            let childRel = relativeDir.isEmpty ? name : "\(relativeDir)/\(name)"
            let isDir = entry.isDirectory

            if isDir {
                ensuredRemoteDirs.insert(fullSharePath(for: childRel))
                try await walkDirectory(
                    relativeDir: childRel,
                    ignoreSystemJunk: ignoreSystemJunk,
                    into: &results
                )
            } else if entry.isRegularFile || !entry.isSymbolicLink {
                let normRel = RemoteItem.normalizeRelativePath(childRel)
                let item = RemoteItem(
                    name: name.precomposedStringWithCanonicalMapping,
                    relativePath: normRel,
                    isDirectory: false,
                    size: entry.fileSize ?? 0,
                    modifiedDate: entry.contentModificationDate
                )
                results[normRel] = item
            }
        }
    }

    func downloadFile(
        relativePath: String,
        to destinationURL: URL,
        expectedModifiedDate: Date?,
        onProgress: (@Sendable (Int64, Int64) -> Bool)? = nil
    ) async throws {
        let parentDir = destinationURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: parentDir.path) {
            try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        }

        let tempURL = parentDir.appendingPathComponent(".ipadsync_dl_\(UUID().uuidString).tmp")
        defer {
            if FileManager.default.fileExists(atPath: tempURL.path) {
                try? FileManager.default.removeItem(at: tempURL)
            }
        }

        let remotePath = fullSharePath(for: relativePath)
        try await manager.downloadItem(atPath: remotePath, to: tempURL) { written, total in
            if Task.isCancelled { return false }
            return onProgress?(written, total) ?? true
        }

        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try FileManager.default.removeItem(at: destinationURL)
        }
        try FileManager.default.moveItem(at: tempURL, to: destinationURL)

        if let mtime = expectedModifiedDate {
            try? FileManager.default.setAttributes([.modificationDate: mtime], ofItemAtPath: destinationURL.path)
        }
    }

    func uploadFile(
        from localURL: URL,
        toRelativePath relativePath: String,
        overwritingExisting: Bool,
        onProgress: (@Sendable (Int64) -> Bool)? = nil
    ) async throws -> Date {
        try await ensureRemoteParentDirectory(for: relativePath)
        let targetPath = fullSharePath(for: relativePath)
        let tempRemotePath = "\(targetPath).ipadsync_tmp"

        if overwritingExisting {
            try? await manager.removeFile(atPath: tempRemotePath)
            do {
                try await manager.uploadItem(at: localURL, toPath: tempRemotePath) { sent in
                    if Task.isCancelled { return false }
                    return onProgress?(sent) ?? true
                }
                try? await manager.removeFile(atPath: targetPath)
                try await manager.moveItem(atPath: tempRemotePath, toPath: targetPath)
            } catch {
                try? await manager.removeFile(atPath: tempRemotePath)
                try? await manager.removeFile(atPath: targetPath)
                try await manager.uploadItem(at: localURL, toPath: targetPath) { sent in
                    if Task.isCancelled { return false }
                    return onProgress?(sent) ?? true
                }
            }
        } else {
            try? await manager.removeFile(atPath: targetPath)
            try await manager.uploadItem(at: localURL, toPath: targetPath) { sent in
                if Task.isCancelled { return false }
                return onProgress?(sent) ?? true
            }
        }

        if let attrs = try? await manager.attributesOfItem(atPath: targetPath),
           let remoteDate = attrs[.contentModificationDateKey] as? Date {
            return remoteDate
        }
        return Date()
    }

    func deleteRemoteFile(relativePath: String) async throws {
        let targetPath = fullSharePath(for: relativePath)
        try await manager.removeItem(atPath: targetPath)
    }
}

enum SMBClientService {
    static func passwordKey(for pairId: UUID) -> String {
        "smb_password_\(pairId.uuidString)"
    }

    static func savePassword(_ password: String, for pairId: UUID) {
        KeychainHelper.saveString(password, forKey: passwordKey(for: pairId))
    }

    static func loadPassword(for pairId: UUID) -> String {
        KeychainHelper.loadString(forKey: passwordKey(for: pairId)) ?? ""
    }

    static func deletePassword(for pairId: UUID) {
        KeychainHelper.delete(forKey: passwordKey(for: pairId))
    }

    static func listShares(config: SMBConnectionConfig, password: String) async throws -> [String] {
        guard let serverURL = config.normalizedServerURL else {
            throw SMBServiceError.invalidServerURL
        }
        let credential: URLCredential
        if config.isGuest || config.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            credential = URLCredential(user: "guest", password: "", persistence: .forSession)
        } else {
            credential = URLCredential(user: config.username, password: password, persistence: .forSession)
        }
        guard let manager = SMB2Manager(url: serverURL, domain: config.domain, credential: credential) else {
            throw SMBServiceError.invalidServerURL
        }
        manager.timeout = 30.0
        let shares = try await manager.listShares(enumerateHidden: false)
        return shares.map(\.name).sorted()
    }

    static func listSubfolders(
        config: SMBConnectionConfig,
        password: String,
        subpath: String
    ) async throws -> [RemoteItem] {
        guard let serverURL = config.normalizedServerURL else {
            throw SMBServiceError.invalidServerURL
        }
        let credential: URLCredential = (config.isGuest || config.username.isEmpty)
            ? URLCredential(user: "guest", password: "", persistence: .forSession)
            : URLCredential(user: config.username, password: password, persistence: .forSession)
        guard let manager = SMB2Manager(url: serverURL, domain: config.domain, credential: credential) else {
            throw SMBServiceError.invalidServerURL
        }
        manager.timeout = 30.0
        try await manager.connectShare(name: config.shareName, encrypted: false)
        defer {
            Task { try? await manager.disconnectShare(gracefully: true) }
        }

        let cleanPath = RemoteItem.normalizeRelativePath(subpath)
        let entries = try await manager.contentsOfDirectory(atPath: cleanPath, recursive: false)
        var folders: [RemoteItem] = []
        for entry in entries {
            guard let name = entry.name, !name.isEmpty, name != ".", name != ".." else { continue }
            if entry.isDirectory {
                let rel = cleanPath.isEmpty ? name : "\(cleanPath)/\(name)"
                folders.append(
                    RemoteItem(
                        name: name,
                        relativePath: rel,
                        isDirectory: true,
                        modifiedDate: entry.contentModificationDate
                    )
                )
            }
        }
        return folders.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
