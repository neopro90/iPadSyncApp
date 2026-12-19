import Foundation
import CryptoKit

enum VaultCryptoError: LocalizedError {
    case corruptedHeader
    case corruptedChunk
    case sealFailure
    case fileStreamFailure

    var errorDescription: String? {
        switch self {
        case .corruptedHeader:
            return "Tệp mã hoá trong Kho Riêng Tư không đúng định dạng header."
        case .corruptedChunk:
            return "Dữ liệu khối mã hoá AES-GCM bị hỏng hoặc không hợp lệ."
        case .sealFailure:
            return "Không thể đóng gói khối mã hoá AES-256-GCM."
        case .fileStreamFailure:
            return "Không mở được luồng đọc/ghi tệp mã hoá."
        }
    }
}

final class VaultCryptoService: @unchecked Sendable {
    static let shared = VaultCryptoService()

    private static let masterKeyAccount = "private_vault_aes256_master_key_v1"
    private static let magicBytes: [UInt8] = [0x49, 0x53, 0x56, 0x31, 0x45, 0x4E, 0x43, 0x00] // "ISV1ENC\0"
    private static let headerLength = 16 // 8-byte magic + 8-byte big-endian UInt64 plaintext length
    private static let chunkPlaintextSize = 4 * 1024 * 1024 // 4 MB streaming chunks

    private let keyLock = NSLock()
    private var cachedMasterKey: SymmetricKey? = nil

    private init() {
        _ = masterKey()
    }

    private func masterKey() -> SymmetricKey {
        keyLock.lock()
        defer { keyLock.unlock() }

        if let existing = cachedMasterKey {
            return existing
        }

        if let storedData = KeychainHelper.loadData(forKey: Self.masterKeyAccount),
           storedData.count == 32 {
            let key = SymmetricKey(data: storedData)
            cachedMasterKey = key
            return key
        }

        let newKey = SymmetricKey(size: .bits256)
        let rawBytes = newKey.withUnsafeBytes { Data($0) }
        KeychainHelper.saveData(rawBytes, forKey: Self.masterKeyAccount)
        cachedMasterKey = newKey
        return newKey
    }

    // MARK: - Inspection Helpers

    func isEncryptedFile(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 8), head.count == 8 else { return false }
        return Array(head) == Self.magicBytes
    }

    func logicalPlaintextSize(of url: URL) -> Int64 {
        if let handle = try? FileHandle(forReadingFrom: url) {
            defer { try? handle.close() }
            if let header = try? handle.read(upToCount: Self.headerLength),
               header.count == Self.headerLength,
               Array(header.prefix(8)) == Self.magicBytes {
                var rawLen: UInt64 = 0
                _ = withUnsafeMutableBytes(of: &rawLen) { ptr in
                    header.suffix(8).copyBytes(to: ptr)
                }
                return Int64(UInt64(bigEndian: rawLen))
            }
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    // MARK: - Streaming Chunked AES-256-GCM Encryption

    func encryptFileInPlace(at fileURL: URL, preservingModifiedDate: Date? = nil) throws {
        if isEncryptedFile(at: fileURL) {
            if let mod = preservingModifiedDate {
                try? FileManager.default.setAttributes([.modificationDate: mod], ofItemAtPath: fileURL.path)
            }
            return
        }

        let fm = FileManager.default
        let attrs = try fm.attributesOfItem(atPath: fileURL.path)
        let originalSize = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let originalModDate = preservingModifiedDate ?? (attrs[.modificationDate] as? Date)

        let parentDir = fileURL.deletingLastPathComponent()
        let tempOutURL = parentDir.appendingPathComponent(".ipadsync_enc_\(UUID().uuidString).tmp")
        fm.createFile(
            atPath: tempOutURL.path,
            contents: nil,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )
        defer {
            if fm.fileExists(atPath: tempOutURL.path) {
                try? fm.removeItem(at: tempOutURL)
            }
        }

        let readHandle = try FileHandle(forReadingFrom: fileURL)
        defer { try? readHandle.close() }

        let writeHandle = try FileHandle(forWritingTo: tempOutURL)
        defer { try? writeHandle.close() }

        // Write 16-byte header
        var headerData = Data(Self.magicBytes)
        var bigSize = originalSize.bigEndian
        withUnsafeBytes(of: &bigSize) { headerData.append(contentsOf: $0) }
        try writeHandle.write(contentsOf: headerData)

        let key = masterKey()
        while true {
            let chunkOpt = try readHandle.read(upToCount: Self.chunkPlaintextSize)
            guard let chunk = chunkOpt, !chunk.isEmpty else { break }

            let sealed = try AES.GCM.seal(chunk, using: key)
            guard let combined = sealed.combined else {
                throw VaultCryptoError.sealFailure
            }
            var bigChunkLen = UInt32(combined.count).bigEndian
            var prefix = Data()
            withUnsafeBytes(of: &bigChunkLen) { prefix.append(contentsOf: $0) }
            try writeHandle.write(contentsOf: prefix)
            try writeHandle.write(contentsOf: combined)
        }

        try writeHandle.close()
        try readHandle.close()

        try fm.removeItem(at: fileURL)
        try fm.moveItem(at: tempOutURL, to: fileURL)

        if let mod = originalModDate {
            try? fm.setAttributes([.modificationDate: mod], ofItemAtPath: fileURL.path)
        }
    }

    func decryptFileInPlaceIfEncrypted(at fileURL: URL) throws {
        guard isEncryptedFile(at: fileURL) else { return }
        let fm = FileManager.default
        let attrs = try? fm.attributesOfItem(atPath: fileURL.path)
        let modDate = attrs?[.modificationDate] as? Date

        let parentDir = fileURL.deletingLastPathComponent()
        let tempPlainURL = parentDir.appendingPathComponent(".ipadsync_dec_\(UUID().uuidString).tmp")
        defer {
            if fm.fileExists(atPath: tempPlainURL.path) {
                try? fm.removeItem(at: tempPlainURL)
            }
        }

        try decryptToFile(from: fileURL, to: tempPlainURL)
        try fm.removeItem(at: fileURL)
        try fm.moveItem(at: tempPlainURL, to: fileURL)
        if let mod = modDate {
            try? fm.setAttributes([.modificationDate: mod], ofItemAtPath: fileURL.path)
        }
    }

    // MARK: - Direct In-RAM Plaintext -> Encrypted Disk Write (Zero plaintext ever hits disk)

    func writeEncryptedData(_ plainData: Data, to destinationURL: URL, preservingModifiedDate: Date? = nil) throws {
        let fm = FileManager.default
        let parentDir = destinationURL.deletingLastPathComponent()
        if !fm.fileExists(atPath: parentDir.path) {
            try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        }

        let tempOutURL = parentDir.appendingPathComponent(".ipadsync_ram_enc_\(UUID().uuidString).tmp")
        fm.createFile(
            atPath: tempOutURL.path,
            contents: nil,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )
        defer {
            if fm.fileExists(atPath: tempOutURL.path) {
                try? fm.removeItem(at: tempOutURL)
            }
        }

        let writeHandle = try FileHandle(forWritingTo: tempOutURL)
        defer { try? writeHandle.close() }

        var headerData = Data(Self.magicBytes)
        var bigSize = UInt64(plainData.count).bigEndian
        withUnsafeBytes(of: &bigSize) { headerData.append(contentsOf: $0) }
        try writeHandle.write(contentsOf: headerData)

        let key = masterKey()
        var offset = 0
        while offset < plainData.count {
            let end = min(plainData.count, offset + Self.chunkPlaintextSize)
            let slice = plainData.subdata(in: offset..<end)
            let sealed = try AES.GCM.seal(slice, using: key)
            guard let combined = sealed.combined else {
                throw VaultCryptoError.sealFailure
            }
            var bigChunkLen = UInt32(combined.count).bigEndian
            var prefix = Data()
            withUnsafeBytes(of: &bigChunkLen) { prefix.append(contentsOf: $0) }
            try writeHandle.write(contentsOf: prefix)
            try writeHandle.write(contentsOf: combined)
            offset = end
        }

        try writeHandle.close()

        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }
        try fm.moveItem(at: tempOutURL, to: destinationURL)

        let mod = preservingModifiedDate ?? Date()
        try? fm.setAttributes([.modificationDate: mod], ofItemAtPath: destinationURL.path)
    }

    // MARK: - In-Memory Decryption (Images never touch disk in plaintext!)

    func decryptFileToMemory(at fileURL: URL) throws -> Data {
        if !isEncryptedFile(at: fileURL) {
            return try Data(contentsOf: fileURL)
        }

        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        guard let header = try handle.read(upToCount: Self.headerLength),
              header.count == Self.headerLength,
              Array(header.prefix(8)) == Self.magicBytes else {
            throw VaultCryptoError.corruptedHeader
        }

        var rawSize: UInt64 = 0
        _ = withUnsafeMutableBytes(of: &rawSize) { ptr in
            header.suffix(8).copyBytes(to: ptr)
        }
        let expectedSize = Int(UInt64(bigEndian: rawSize))
        var result = Data()
        if expectedSize > 0 && expectedSize < 256 * 1024 * 1024 {
            result.reserveCapacity(expectedSize)
        }

        let key = masterKey()
        while true {
            guard let lenBytes = try handle.read(upToCount: 4), !lenBytes.isEmpty else {
                break
            }
            guard lenBytes.count == 4 else {
                throw VaultCryptoError.corruptedChunk
            }
            var rawChunkLen: UInt32 = 0
            _ = withUnsafeMutableBytes(of: &rawChunkLen) { ptr in
                lenBytes.copyBytes(to: ptr)
            }
            let chunkLen = Int(UInt32(bigEndian: rawChunkLen))
            guard chunkLen > 28,
                  let combined = try handle.read(upToCount: chunkLen),
                  combined.count == chunkLen else {
                throw VaultCryptoError.corruptedChunk
            }

            let box = try AES.GCM.SealedBox(combined: combined)
            let plain = try AES.GCM.open(box, using: key)
            result.append(plain)
        }

        return result
    }

    // MARK: - Ephemeral Protected File Decryption (Large Videos & 2-Way Upload)

    private func ephemeralDecryptDirectory() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PrivateEphemeral", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.complete]
            )
        }
        return dir
    }

    func decryptToEphemeralTempFile(from sourceURL: URL) throws -> URL {
        if !isEncryptedFile(at: sourceURL) {
            return sourceURL
        }
        let ext = sourceURL.pathExtension
        let name = ext.isEmpty ? UUID().uuidString : "\(UUID().uuidString).\(ext)"
        let outURL = ephemeralDecryptDirectory().appendingPathComponent(name)
        try decryptToFile(from: sourceURL, to: outURL)
        return outURL
    }

    func decryptToFile(from encryptedURL: URL, to destinationURL: URL) throws {
        let fm = FileManager.default
        if !isEncryptedFile(at: encryptedURL) {
            if fm.fileExists(atPath: destinationURL.path) {
                try fm.removeItem(at: destinationURL)
            }
            try fm.copyItem(at: encryptedURL, to: destinationURL)
            return
        }

        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }
        fm.createFile(
            atPath: destinationURL.path,
            contents: nil,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )

        let readHandle = try FileHandle(forReadingFrom: encryptedURL)
        defer { try? readHandle.close() }

        let writeHandle = try FileHandle(forWritingTo: destinationURL)
        defer { try? writeHandle.close() }

        guard let header = try readHandle.read(upToCount: Self.headerLength),
              header.count == Self.headerLength,
              Array(header.prefix(8)) == Self.magicBytes else {
            throw VaultCryptoError.corruptedHeader
        }

        let key = masterKey()
        while true {
            guard let lenBytes = try readHandle.read(upToCount: 4), !lenBytes.isEmpty else {
                break
            }
            guard lenBytes.count == 4 else {
                throw VaultCryptoError.corruptedChunk
            }
            var rawChunkLen: UInt32 = 0
            _ = withUnsafeMutableBytes(of: &rawChunkLen) { ptr in
                lenBytes.copyBytes(to: ptr)
            }
            let chunkLen = Int(UInt32(bigEndian: rawChunkLen))
            guard chunkLen > 28,
                  let combined = try readHandle.read(upToCount: chunkLen),
                  combined.count == chunkLen else {
                throw VaultCryptoError.corruptedChunk
            }

            let box = try AES.GCM.SealedBox(combined: combined)
            let plain = try AES.GCM.open(box, using: key)
            try writeHandle.write(contentsOf: plain)
        }
    }

    func purgeEphemeralDecryptedFiles() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PrivateEphemeral", isDirectory: true)
        if FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    /// Cryptographic shredding: destroys the cached AES-256 master key and generates a fresh random key after Keychain wipe.
    func destroyAndRotateMasterKey() {
        keyLock.lock()
        cachedMasterKey = nil
        keyLock.unlock()
        KeychainHelper.delete(forKey: Self.masterKeyAccount)
        _ = masterKey()
    }

    /// Encrypts any legacy plaintext files sitting inside PrivateVault/Folders/
    func encryptAllUnencryptedFilesInPrivateVault() {
        let root = VaultStorageConfig.privateVaultFoldersRootURL()
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        for case let fileURL as URL in enumerator {
            if let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
               vals.isRegularFile == true,
               !isEncryptedFile(at: fileURL) {
                try? encryptFileInPlace(at: fileURL, preservingModifiedDate: vals.contentModificationDate)
            }
        }
    }

    /// Decrypts files in a folder when user explicitly switches a folder from Private back to Public
    func decryptAllFilesInDirectory(_ directoryURL: URL) {
        guard let enumerator = FileManager.default.enumerator(
            at: directoryURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        for case let fileURL as URL in enumerator {
            if let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey]),
               vals.isRegularFile == true,
               isEncryptedFile(at: fileURL) {
                try? decryptFileInPlaceIfEncrypted(at: fileURL)
            }
        }
    }
}
