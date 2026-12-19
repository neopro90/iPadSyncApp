import Foundation

enum GoogleDriveError: LocalizedError {
    case httpError(Int, String)
    case missingUploadLocation
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .httpError(let code, let body):
            return "Google Drive API lỗi (\(code)): \(body)"
        case .missingUploadLocation:
            return "Không khởi tạo được phiên tải lên (Resumable Upload) của Google Drive."
        case .invalidResponse:
            return "Phản hồi từ Google Drive không hợp lệ."
        }
    }
}

final class GoogleDriveSession: @unchecked Sendable {
    static let folderMimeType = "application/vnd.google-apps.folder"

    let rootFolderId: String
    let selectedSubfolders: [GoogleDriveSubfolderTarget]
    private var folderIdCache: [String: String] = [:]

    init(rootFolderId: String, selectedSubfolders: [GoogleDriveSubfolderTarget] = []) {
        let trimmed = rootFolderId.trimmingCharacters(in: .whitespacesAndNewlines)
        self.rootFolderId = trimmed.isEmpty ? "root" : trimmed
        self.selectedSubfolders = selectedSubfolders
        self.folderIdCache[""] = self.rootFolderId
        for sub in selectedSubfolders {
            let safeName = sub.folderName.replacingOccurrences(of: "/", with: "_")
            if !safeName.isEmpty {
                self.folderIdCache[safeName] = sub.folderId
            }
        }
    }

    private func accessToken() async throws -> String {
        try await GoogleOAuthService.shared.validAccessToken()
    }

    struct DriveFileDTO: Decodable {
        let id: String
        let name: String
        let mimeType: String
        let size: String?
        let modifiedTime: String?
        let md5Checksum: String?
    }

    private struct FileListResponse: Decodable {
        let nextPageToken: String?
        let files: [DriveFileDTO]
    }

    static func parseDriveDate(_ raw: String?) -> Date? {
        guard let raw = raw, !raw.isEmpty else { return nil }
        let frac = ISO8601DateFormatter()
        frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = frac.date(from: raw) {
            return d
        }
        let std = ISO8601DateFormatter()
        std.formatOptions = [.withInternetDateTime]
        return std.date(from: raw)
    }

    func listChildren(folderId: String, foldersOnly: Bool = false) async throws -> [DriveFileDTO] {
        var all: [DriveFileDTO] = []
        var pageToken: String? = nil

        let escapedParent = folderId.replacingOccurrences(of: "'", with: "\\'")
        var query = "'\(escapedParent)' in parents and trashed = false"
        if foldersOnly {
            query += " and mimeType = '\(Self.folderMimeType)'"
        }

        repeat {
            try Task.checkCancellation()
            let token = try await accessToken()
            var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
            var items: [URLQueryItem] = [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "fields", value: "nextPageToken,files(id,name,mimeType,size,modifiedTime,md5Checksum)"),
                URLQueryItem(name: "pageSize", value: "500"),
                URLQueryItem(name: "supportsAllDrives", value: "true"),
                URLQueryItem(name: "includeItemsFromAllDrives", value: "true")
            ]
            if let pageToken = pageToken {
                items.append(URLQueryItem(name: "pageToken", value: pageToken))
            }
            comps.queryItems = items

            var req = URLRequest(url: comps.url!)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, resp) = try await URLSession.shared.data(for: req)
            try Self.validateHTTP(response: resp, data: data)

            let decoded = try JSONDecoder().decode(FileListResponse.self, from: data)
            all.append(contentsOf: decoded.files)
            pageToken = decoded.nextPageToken
        } while pageToken != nil

        return all
    }

    func scanRemoteTree(ignoreSystemJunk: Bool) async throws -> [String: RemoteItem] {
        var results: [String: RemoteItem] = [:]
        folderIdCache[""] = rootFolderId

        if !selectedSubfolders.isEmpty {
            for sub in selectedSubfolders {
                let safeName = sub.folderName.replacingOccurrences(of: "/", with: "_")
                guard !safeName.isEmpty else { continue }
                folderIdCache[safeName] = sub.folderId
                try await walkFolder(
                    folderId: sub.folderId,
                    relativeDir: safeName,
                    ignoreSystemJunk: ignoreSystemJunk,
                    into: &results
                )
            }
        } else {
            try await walkFolder(
                folderId: rootFolderId,
                relativeDir: "",
                ignoreSystemJunk: ignoreSystemJunk,
                into: &results
            )
        }
        return results
    }

    private func walkFolder(
        folderId: String,
        relativeDir: String,
        ignoreSystemJunk: Bool,
        into results: inout [String: RemoteItem]
    ) async throws {
        try Task.checkCancellation()
        let children = try await listChildren(folderId: folderId, foldersOnly: false)

        for child in children {
            let safeName = child.name.replacingOccurrences(of: "/", with: "_")
            if ignoreSystemJunk && RemoteItem.isSystemJunkFile(name: safeName) {
                continue
            }

            let childRel = relativeDir.isEmpty ? safeName : "\(relativeDir)/\(safeName)"

            if child.mimeType == Self.folderMimeType {
                folderIdCache[childRel] = child.id
                try await walkFolder(
                    folderId: child.id,
                    relativeDir: childRel,
                    ignoreSystemJunk: ignoreSystemJunk,
                    into: &results
                )
            } else if child.mimeType.hasPrefix("application/vnd.google-apps.") {
                // Skip virtual Google Docs/Sheets/Slides shortcuts during binary 2-way sync
                continue
            } else {
                let fileSize = Int64(child.size ?? "0") ?? 0
                let normRel = RemoteItem.normalizeRelativePath(childRel)
                let item = RemoteItem(
                    name: safeName.precomposedStringWithCanonicalMapping,
                    relativePath: normRel,
                    isDirectory: false,
                    size: fileSize,
                    modifiedDate: Self.parseDriveDate(child.modifiedTime),
                    remoteId: child.id,
                    md5Checksum: child.md5Checksum,
                    mimeType: child.mimeType
                )
                if let prev = results[normRel] {
                    // Deterministic tie-breaker when Google Drive has duplicate same-name files in one folder
                    let prevDate = prev.modifiedDate ?? .distantPast
                    let newDate = item.modifiedDate ?? .distantPast
                    if newDate > prevDate || (newDate == prevDate && (item.remoteId ?? "") < (prev.remoteId ?? "")) {
                        results[normRel] = item
                    }
                } else {
                    results[normRel] = item
                }
            }
        }
    }

    func ensureRemoteFolderId(for relativeFolderPath: String) async throws -> String {
        let normalized = RemoteItem.normalizeRelativePath(relativeFolderPath)
        if normalized.isEmpty {
            return rootFolderId
        }
        if let cached = folderIdCache[normalized] {
            return cached
        }

        let parts = normalized.split(separator: "/").map(String.init)
        var currentRel = ""
        var parentId = rootFolderId

        for part in parts {
            currentRel = currentRel.isEmpty ? part : "\(currentRel)/\(part)"
            if let cached = folderIdCache[currentRel] {
                parentId = cached
                continue
            }
            if let existing = try await findChildFolder(name: part, parentId: parentId) {
                folderIdCache[currentRel] = existing
                parentId = existing
            } else {
                let created = try await createFolder(name: part, parentId: parentId)
                folderIdCache[currentRel] = created
                parentId = created
            }
        }
        return parentId
    }

    private func findChildFolder(name: String, parentId: String) async throws -> String? {
        let token = try await accessToken()
        let escapedParent = parentId.replacingOccurrences(of: "'", with: "\\'")
        let escapedName = name
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
        let q = "'\(escapedParent)' in parents and name = '\(escapedName)' and mimeType = '\(Self.folderMimeType)' and trashed = false"

        var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        comps.queryItems = [
            URLQueryItem(name: "q", value: q),
            URLQueryItem(name: "fields", value: "files(id,name)"),
            URLQueryItem(name: "pageSize", value: "5"),
            URLQueryItem(name: "supportsAllDrives", value: "true"),
            URLQueryItem(name: "includeItemsFromAllDrives", value: "true")
        ]

        var req = URLRequest(url: comps.url!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await URLSession.shared.data(for: req)
        try Self.validateHTTP(response: resp, data: data)

        let decoded = try JSONDecoder().decode(FileListResponse.self, from: data)
        return decoded.files.first?.id
    }

    private func findChildFile(name: String, parentId: String) async throws -> String? {
        let token = try await accessToken()
        let escapedParent = parentId.replacingOccurrences(of: "'", with: "\\'")
        let escapedName = name
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
        let q = "'\(escapedParent)' in parents and name = '\(escapedName)' and mimeType != '\(Self.folderMimeType)' and trashed = false"

        var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        comps.queryItems = [
            URLQueryItem(name: "q", value: q),
            URLQueryItem(name: "fields", value: "files(id,name)"),
            URLQueryItem(name: "pageSize", value: "5"),
            URLQueryItem(name: "supportsAllDrives", value: "true"),
            URLQueryItem(name: "includeItemsFromAllDrives", value: "true")
        ]

        var req = URLRequest(url: comps.url!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await URLSession.shared.data(for: req)
        try Self.validateHTTP(response: resp, data: data)

        let decoded = try JSONDecoder().decode(FileListResponse.self, from: data)
        return decoded.files.first?.id
    }

    private func createFolder(name: String, parentId: String) async throws -> String {
        let token = try await accessToken()
        var req = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files?fields=id,name,mimeType&supportsAllDrives=true")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")

        let payload: [String: Any] = [
            "name": name,
            "mimeType": Self.folderMimeType,
            "parents": [parentId]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, resp) = try await URLSession.shared.data(for: req)
        try Self.validateHTTP(response: resp, data: data)

        let dto = try JSONDecoder().decode(DriveFileDTO.self, from: data)
        return dto.id
    }

    func downloadFile(
        fileId: String,
        to destinationURL: URL,
        expectedModifiedDate: Date?
    ) async throws {
        let token = try await accessToken()
        let parentDir = destinationURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: parentDir.path) {
            try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        }

        var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/files/\(fileId)")!
        comps.queryItems = [
            URLQueryItem(name: "alt", value: "media"),
            URLQueryItem(name: "supportsAllDrives", value: "true")
        ]

        var req = URLRequest(url: comps.url!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (tempDownloadedURL, resp) = try await URLSession.shared.download(for: req)
        defer {
            if FileManager.default.fileExists(atPath: tempDownloadedURL.path) {
                try? FileManager.default.removeItem(at: tempDownloadedURL)
            }
        }
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let errBody = (try? String(contentsOf: tempDownloadedURL, encoding: .utf8)) ?? "HTTP \(http.statusCode)"
            throw GoogleDriveError.httpError(http.statusCode, errBody)
        }

        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try FileManager.default.removeItem(at: destinationURL)
        }
        try FileManager.default.moveItem(at: tempDownloadedURL, to: destinationURL)

        if let mtime = expectedModifiedDate {
            try? FileManager.default.setAttributes([.modificationDate: mtime], ofItemAtPath: destinationURL.path)
        }
    }

    func uploadFile(
        from localURL: URL,
        toRelativePath relativePath: String,
        existingFileId: String?
    ) async throws -> (fileId: String, modifiedDate: Date) {
        let normalized = RemoteItem.normalizeRelativePath(relativePath)
        let parts = normalized.split(separator: "/").map(String.init)
        let fileName = parts.last ?? localURL.lastPathComponent
        let parentRel = parts.dropLast().joined(separator: "/")

        let token = try await accessToken()
        let fileAttrs = try FileManager.default.attributesOfItem(atPath: localURL.path)
        let fileSize = (fileAttrs[.size] as? NSNumber)?.int64Value ?? 0

        let initURL: URL
        let initMethod: String
        var metadataPayload: [String: Any] = ["name": fileName]

        var resolvedExistingId = existingFileId
        var resolvedParentId: String? = nil
        if resolvedExistingId == nil || resolvedExistingId?.isEmpty == true {
            let parentFolderId = try await ensureRemoteFolderId(for: parentRel)
            resolvedParentId = parentFolderId
            resolvedExistingId = try? await findChildFile(name: fileName, parentId: parentFolderId)
        }

        if let targetId = resolvedExistingId, !targetId.isEmpty {
            initURL = URL(string: "https://www.googleapis.com/upload/drive/v3/files/\(targetId)?uploadType=resumable&fields=id,name,mimeType,size,modifiedTime&supportsAllDrives=true")!
            initMethod = "PATCH"
        } else {
            let parentFolderId: String
            if let pid = resolvedParentId {
                parentFolderId = pid
            } else {
                parentFolderId = try await ensureRemoteFolderId(for: parentRel)
            }
            metadataPayload["parents"] = [parentFolderId]
            initURL = URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&fields=id,name,mimeType,size,modifiedTime&supportsAllDrives=true")!
            initMethod = "POST"
        }

        var initReq = URLRequest(url: initURL)
        initReq.httpMethod = initMethod
        initReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        initReq.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        initReq.setValue("\(fileSize)", forHTTPHeaderField: "X-Upload-Content-Length")
        initReq.setValue("application/octet-stream", forHTTPHeaderField: "X-Upload-Content-Type")
        initReq.httpBody = try JSONSerialization.data(withJSONObject: metadataPayload)

        let (initData, initResp) = try await URLSession.shared.data(for: initReq)
        try Self.validateHTTP(response: initResp, data: initData)

        guard let httpInit = initResp as? HTTPURLResponse,
              let locationStr = httpInit.value(forHTTPHeaderField: "Location"),
              let uploadSessionURL = URL(string: locationStr) else {
            throw GoogleDriveError.missingUploadLocation
        }

        var putReq = URLRequest(url: uploadSessionURL)
        putReq.httpMethod = "PUT"
        putReq.setValue("\(fileSize)", forHTTPHeaderField: "Content-Length")
        putReq.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")

        let (uploadData, uploadResp) = try await URLSession.shared.upload(for: putReq, fromFile: localURL)
        try Self.validateHTTP(response: uploadResp, data: uploadData)

        let dto = try JSONDecoder().decode(DriveFileDTO.self, from: uploadData)
        let modDate = Self.parseDriveDate(dto.modifiedTime) ?? Date()
        return (dto.id, modDate)
    }

    func trashFile(fileId: String) async throws {
        let token = try await accessToken()
        var req = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files/\(fileId)?supportsAllDrives=true")!)
        req.httpMethod = "PATCH"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["trashed": true])

        let (data, resp) = try await URLSession.shared.data(for: req)
        try Self.validateHTTP(response: resp, data: data)
    }

    static func validateHTTP(response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else {
            throw GoogleDriveError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw GoogleDriveError.httpError(http.statusCode, body)
        }
    }
}
