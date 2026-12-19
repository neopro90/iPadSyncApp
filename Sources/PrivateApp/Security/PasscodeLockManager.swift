import Foundation
import LocalAuthentication
import CryptoKit
import UIKit

enum PasscodeTier: Sendable {
    case appEntry
    case privateLibrary
}

@MainActor
final class PasscodeLockManager: ObservableObject {
    static let shared = PasscodeLockManager()

    static let maxAllowedFailedAttempts = 10

    // Tier 2 (App Entry) Keys
    private static let appHashKey = "vault_passcode_sha256_v2"
    private static let appSaltKey = "vault_passcode_salt_v2"
    private static let appLengthKey = "vault_passcode_length_v2"
    private static let appBiometricsKey = "vault_biometrics_enabled_v2"

    // Tier 3 (Private Library) Keys
    private static let privHashKey = "tier3_private_library_sha256_v1"
    private static let privSaltKey = "tier3_private_library_salt_v1"
    private static let privLengthKey = "tier3_private_library_length_v1"
    private static let autoLockPrivOnTabSwitchKey = "tier3_autolock_on_tab_switch_v1"

    // Persisted brute-force counter across app restarts
    private static let persistedFailedCountKey = "global_failed_pin_attempts_v1"

    // Tier 2 State
    @Published private(set) var isPasscodeSet: Bool = false
    @Published private(set) var isLocked: Bool = true
    @Published private(set) var pinLength: Int = 4

    // Tier 3 State (Private Library)
    @Published private(set) var isPrivatePasscodeSet: Bool = false
    @Published private(set) var isPrivateLibraryUnlocked: Bool = false
    @Published private(set) var privatePinLength: Int = 4

    @Published private(set) var totalFailedAttempts: Int = 0
    @Published private(set) var showPrivacyShield: Bool = false

    /// Incremented whenever a 10-attempt self-destruct resets the app, allowing open sheets to dismiss cleanly.
    @Published private(set) var factoryResetGeneration: Int = 0

    @Published var biometricsEnabled: Bool {
        didSet {
            UserDefaults.standard.set(biometricsEnabled, forKey: Self.appBiometricsKey)
        }
    }

    @Published var autoLockPrivateOnTabSwitch: Bool {
        didSet {
            UserDefaults.standard.set(autoLockPrivateOnTabSwitch, forKey: Self.autoLockPrivOnTabSwitchKey)
        }
    }

    private init() {
        let savedBio = UserDefaults.standard.object(forKey: Self.appBiometricsKey) as? Bool
        self.biometricsEnabled = savedBio ?? true

        let savedTabLock = UserDefaults.standard.object(forKey: Self.autoLockPrivOnTabSwitchKey) as? Bool
        self.autoLockPrivateOnTabSwitch = savedTabLock ?? true

        let savedAppLen = UserDefaults.standard.integer(forKey: Self.appLengthKey)
        self.pinLength = (savedAppLen == 6) ? 6 : 4

        let savedPrivLen = UserDefaults.standard.integer(forKey: Self.privLengthKey)
        self.privatePinLength = (savedPrivLen == 6) ? 6 : 4

        let existingAppHash = KeychainHelper.loadString(forKey: Self.appHashKey)
        self.isPasscodeSet = (existingAppHash != nil && !(existingAppHash?.isEmpty ?? true))

        let existingPrivHash = KeychainHelper.loadString(forKey: Self.privHashKey)
        self.isPrivatePasscodeSet = (existingPrivHash != nil && !(existingPrivHash?.isEmpty ?? true))

        if let savedFailStr = KeychainHelper.loadString(forKey: Self.persistedFailedCountKey),
           let savedFail = Int(savedFailStr) {
            self.totalFailedAttempts = savedFail
        } else {
            self.totalFailedAttempts = 0
        }

        self.isLocked = true
        self.isPrivateLibraryUnlocked = false

        setupLifecycleObservers()
    }

    private func setupLifecycleObservers() {
        NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                if !GoogleOAuthService.shared.isAuthenticating {
                    self.showPrivacyShield = true
                    self.lockPrivateLibrary()
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                if !GoogleOAuthService.shared.isAuthenticating {
                    self.showPrivacyShield = true
                    self.lockPrivateLibrary()
                    if self.isPasscodeSet {
                        self.isLocked = true
                    }
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.showPrivacyShield = false
            }
        }
    }

    // MARK: - Biometrics

    var biometricTypeDescription: String {
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err) else {
            return "Touch ID / Face ID"
        }
        switch ctx.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        default: return "Sinh trắc học"
        }
    }

    var canUseBiometrics: Bool {
        guard biometricsEnabled && isPasscodeSet else { return false }
        let ctx = LAContext()
        var err: NSError?
        return ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err)
    }

    // MARK: - Locking & Failed Attempt Self-Destruct (10 Wrong Attempts -> Full Factory Wipe)

    func lockImmediately() {
        lockPrivateLibrary()
        guard isPasscodeSet else { return }
        isLocked = true
    }

    func lockPrivateLibrary() {
        if isPrivateLibraryUnlocked {
            isPrivateLibraryUnlocked = false
        }
        VaultCryptoService.shared.purgeEphemeralDecryptedFiles()
        Task {
            await VaultThumbnailCache.shared.purgePrivateMemoryCache()
        }
    }

    private func resetFailedCount() {
        totalFailedAttempts = 0
        KeychainHelper.saveString("0", forKey: Self.persistedFailedCountKey)
    }

    /// Records a failed Passcode attempt anywhere in the app. On the 10th wrong attempt, executes full factory self-destruct!
    @discardableResult
    func recordFailedAttemptAndCheckWipe() -> Bool {
        totalFailedAttempts += 1
        KeychainHelper.saveString("\(totalFailedAttempts)", forKey: Self.persistedFailedCountKey)

        if totalFailedAttempts >= Self.maxAllowedFailedAttempts {
            executeFullFactorySelfDestruct()
            return true
        }
        return false
    }

    func executeFullFactorySelfDestruct() {
        // 1. Wipe all local Public & Private files, thumbnails, manifests, and sync configurations
        SyncStore.shared.resetAllDataToFactoryInstall()
        VaultCryptoService.shared.purgeEphemeralDecryptedFiles()

        // 2. Wipe Google OAuth & all Keychain secrets + rotate AES-256 Master Key (cryptographic shredding)
        GoogleOAuthService.shared.resetToFactoryDefaults()
        KeychainHelper.wipeAllStoredItems()
        VaultCryptoService.shared.destroyAndRotateMasterKey()

        // 3. Clear UserDefaults preferences
        if let bundleId = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: bundleId)
            UserDefaults.standard.synchronize()
        }

        // 4. Clear in-memory media indexer & storage stats
        MediaGalleryIndexer.shared.resetToFactoryDefaults()
        StorageQuotaManager.shared.minimumFreeReserveGB = 1.5
        StorageQuotaManager.shared.refresh()

        // 5. Return app to fresh first-install state
        self.totalFailedAttempts = 0
        self.pinLength = 4
        self.privatePinLength = 4
        self.biometricsEnabled = true
        self.autoLockPrivateOnTabSwitch = true
        self.isPasscodeSet = false
        self.isPrivatePasscodeSet = false
        self.isPrivateLibraryUnlocked = false
        self.isLocked = true
        self.showPrivacyShield = false
        self.factoryResetGeneration += 1
    }

    // MARK: - Tier 2 & Tier 3 Matching

    func matchesAppPasscode(_ candidate: String) -> Bool {
        guard let salt = KeychainHelper.loadString(forKey: Self.appSaltKey),
              let expected = KeychainHelper.loadString(forKey: Self.appHashKey) else {
            return false
        }
        return Self.computeHash(pin: candidate, salt: salt) == expected
    }

    func matchesPrivatePasscode(_ candidate: String) -> Bool {
        guard let salt = KeychainHelper.loadString(forKey: Self.privSaltKey),
              let expected = KeychainHelper.loadString(forKey: Self.privHashKey) else {
            return false
        }
        return Self.computeHash(pin: candidate, salt: salt) == expected
    }

    @discardableResult
    func setAppPasscode(_ pin: String, length: Int) -> String? {
        if isPrivatePasscodeSet && matchesPrivatePasscode(pin) {
            return "Không được trùng Passcode còn lại"
        }

        let (salt, digest) = Self.makeSaltedHash(pin: pin)
        KeychainHelper.saveString(salt, forKey: Self.appSaltKey)
        KeychainHelper.saveString(digest, forKey: Self.appHashKey)
        UserDefaults.standard.set(length, forKey: Self.appLengthKey)

        self.pinLength = length
        self.isPasscodeSet = true
        resetFailedCount()
        self.isLocked = false
        return nil
    }

    func verifyAndUnlockApp(pin: String) -> Bool {
        if matchesAppPasscode(pin) {
            resetFailedCount()
            isLocked = false
            showPrivacyShield = false
            return true
        } else {
            recordFailedAttemptAndCheckWipe()
            return false
        }
    }

    func unlockAppWithBiometrics() async {
        guard canUseBiometrics else { return }
        let ctx = LAContext()
        ctx.localizedCancelTitle = "Nhập Passcode"
        do {
            let ok = try await ctx.evaluatePolicy(
                .deviceOwnerAuthenticationWithBiometrics,
                localizedReason: "Mở khoá ứng dụng"
            )
            if ok {
                self.resetFailedCount()
                self.isLocked = false
                self.showPrivacyShield = false
            }
        } catch {
            // Fall back to numeric keypad
        }
    }

    func setPrivateLibraryPasscode(_ pin: String, length: Int) -> String? {
        if isPasscodeSet && matchesAppPasscode(pin) {
            return "Không được trùng Passcode còn lại"
        }

        let (salt, digest) = Self.makeSaltedHash(pin: pin)
        KeychainHelper.saveString(salt, forKey: Self.privSaltKey)
        KeychainHelper.saveString(digest, forKey: Self.privHashKey)
        UserDefaults.standard.set(length, forKey: Self.privLengthKey)

        self.privatePinLength = length
        self.isPrivatePasscodeSet = true
        resetFailedCount()
        self.isPrivateLibraryUnlocked = true
        return nil
    }

    func verifyAndUnlockPrivateLibrary(pin: String) -> Bool {
        if matchesPrivatePasscode(pin) {
            resetFailedCount()
            isPrivateLibraryUnlocked = true
            return true
        } else {
            recordFailedAttemptAndCheckWipe()
            return false
        }
    }

    /// Resets failure counter when a PIN check succeeds in Settings Gate or Change PIN.
    func markSuccessfulVerification() {
        resetFailedCount()
    }

    private static func makeSaltedHash(pin: String) -> (salt: String, hash: String) {
        var saltBytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, saltBytes.count, &saltBytes)
        let salt = Data(saltBytes).base64EncodedString()
        return (salt, computeHash(pin: pin, salt: salt))
    }

    private static func computeHash(pin: String, salt: String) -> String {
        let input = Data("\(salt)::\(pin)".utf8)
        let digest = SHA256.hash(data: input)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
