import Foundation
import Security

enum KeychainHelper {
    private static var serviceName: String {
        (Bundle.main.bundleIdentifier ?? "com.r3p.ipadsync") + ".credentials"
    }
    private static let lock = NSLock()

    static func saveString(_ value: String, forKey key: String) {
        guard let data = value.data(using: .utf8) else { return }
        saveData(data, forKey: key)
    }

    static func loadString(forKey key: String) -> String? {
        guard let data = loadData(forKey: key) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func saveData(_ data: Data, forKey key: String) {
        lock.lock()
        defer { lock.unlock() }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: key
        ]

        SecItemDelete(query as CFDictionary)

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

        let status = SecItemAdd(addQuery as CFDictionary, nil)
        if status != errSecSuccess {
            saveFallback(data: data, forKey: key)
        } else {
            removeFallback(forKey: key)
        }
    }

    static func loadData(forKey key: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data {
            return data
        }
        return loadFallback(forKey: key)
    }

    static func delete(forKey key: String) {
        lock.lock()
        defer { lock.unlock() }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
        removeFallback(forKey: key)
    }

    static func wipeAllStoredItems() {
        lock.lock()
        defer { lock.unlock() }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName
        ]
        SecItemDelete(query as CFDictionary)
        if let url = fallbackFileURL(), FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Sideload Fallback Store (protected in Application Support)

    private static func fallbackFileURL() -> URL? {
        guard let dir = try? VaultStorageConfig.appSupportMetadataDirectoryURL() else {
            return nil
        }
        return dir.appendingPathComponent(".credentials_store.json")
    }

    private static func readFallbackMap() -> [String: String] {
        guard let url = fallbackFileURL(),
              let data = try? Data(contentsOf: url),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return dict
    }

    private static func writeFallbackMap(_ map: [String: String]) {
        guard let url = fallbackFileURL(),
              let data = try? JSONEncoder().encode(map) else {
            return
        }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private static func saveFallback(data: Data, forKey key: String) {
        var map = readFallbackMap()
        map[key] = data.base64EncodedString()
        writeFallbackMap(map)
    }

    private static func loadFallback(forKey key: String) -> Data? {
        let map = readFallbackMap()
        guard let b64 = map[key] else { return nil }
        return Data(base64Encoded: b64)
    }

    private static func removeFallback(forKey key: String) {
        var map = readFallbackMap()
        guard map.removeValue(forKey: key) != nil else { return }
        writeFallbackMap(map)
    }
}
