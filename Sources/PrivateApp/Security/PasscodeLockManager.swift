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

    static let sevenDaysSeconds: TimeInterval = 7 * 24 * 3600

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

    // Emergency Threshold & Action Policy Keys
    private static let tabTapLimitKey = "emergency_tab_tap_limit_v1"
    private static let tabActionModeKey = "emergency_tab_action_mode_v1"
    private static let failPinLimitKey = "emergency_fail_pin_limit_v1"
    private static let failPinActionModeKey = "emergency_fail_pin_action_mode_v1"

    // Persisted brute-force counter & timestamp across app restarts (auto-resets after 7 days)
    private static let persistedFailedCountKey = "global_failed_pin_attempts_v1"
    private static let persistedFailedTimestampKey = "global_failed_pin_last_ts_v1"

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

    /// Number of consecutive taps on a tab to trigger emergency action (2...5, max 5).
    @Published var tabEmergencyTapLimit: Int {
        didSet {
            let clamped = min(5, max(2, tabEmergencyTapLimit))
            if tabEmergencyTapLimit != clamped {
                tabEmergencyTapLimit = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Self.tabTapLimitKey)
        }
    }

    /// Action executed when tab tap threshold is reached (Wipe All vs Encrypt & Hide).
    @Published var tabEmergencyAction: EmergencySecurityAction {
        didSet {
            UserDefaults.standard.set(tabEmergencyAction.rawValue, forKey: Self.tabActionModeKey)
        }
    }

    /// Number of wrong passcode attempts before triggering emergency action (3...10, max 10).
    @Published var maxFailedPasscodeLimit: Int {
        didSet {
            let clamped = min(10, max(3, maxFailedPasscodeLimit))
            if maxFailedPasscodeLimit != clamped {
                maxFailedPasscodeLimit = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Self.failPinLimitKey)
        }
    }

    /// Action executed when failed passcode threshold is reached (Wipe All vs Encrypt & Hide).
    @Published var failedPasscodeAction: EmergencySecurityAction {
        didSet {
            UserDefaults.standard.set(failedPasscodeAction.rawValue, forKey: Self.failPinActionModeKey)
        }
    }

    private init() {
        let savedBio = UserDefaults.standard.object(forKey: Self.appBiometricsKey) as? Bool
        self.biometricsEnabled = savedBio ?? true

        let savedTabLock = UserDefaults.standard.object(forKey: Self.autoLockPrivOnTabSwitchKey) as? Bool
        self.autoLockPrivateOnTabSwitch = savedTabLock ?? true

        let rawTapLim = UserDefaults.standard.integer(forKey: Self.tabTapLimitKey)
        self.tabEmergencyTapLimit = (2...5).contains(rawTapLim) ? rawTapLim : 3

        if let rawTabAct = UserDefaults.standard.string(forKey: Self.tabActionModeKey),
           let parsedTabAct = EmergencySecurityAction(rawValue: rawTabAct) {
            self.tabEmergencyAction = parsedTabAct
        } else {
            self.tabEmergencyAction = .wipeAll
        }

        let rawFailLim = UserDefaults.standard.integer(forKey: Self.failPinLimitKey)
        self.maxFailedPasscodeLimit = (3...10).contains(rawFailLim) ? rawFailLim : 10

        if let rawFailAct = UserDefaults.standard.string(forKey: Self.failPinActionModeKey),
           let parsedFailAct = EmergencySecurityAction(rawValue: rawFailAct) {
            self.failedPasscodeAction = parsedFailAct
        } else {
            self.failedPasscodeAction = .wipeAll
        }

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

        refreshSevenDayCounterExpiry()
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
                self?.refreshSevenDayCounterExpiry()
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
        KeychainHelper.delete(forKey: Self.persistedFailedTimestampKey)
    }

    /// Resets the failed attempt counter if 7 days (604,800 seconds) have elapsed since the last failed attempt.
    func refreshSevenDayCounterExpiry() {
        guard totalFailedAttempts > 0 else { return }
        if let tsStr = KeychainHelper.loadString(forKey: Self.persistedFailedTimestampKey),
           let lastEpoch = TimeInterval(tsStr) {
            if Date().timeIntervalSince1970 - lastEpoch >= Self.sevenDaysSeconds {
                resetFailedCount()
            }
        } else {
            // Initialize timestamp if missing
            KeychainHelper.saveString("\(Date().timeIntervalSince1970)", forKey: Self.persistedFailedTimestampKey)
        }
    }

    /// Records a failed Passcode attempt anywhere in the app. When reaching `maxFailedPasscodeLimit`, executes either Wipe All or Encrypt & Hide!
    @discardableResult
    func recordFailedAttemptAndCheckWipe() -> Bool {
        refreshSevenDayCounterExpiry()

        totalFailedAttempts += 1
        KeychainHelper.saveString("\(totalFailedAttempts)", forKey: Self.persistedFailedCountKey)
        KeychainHelper.saveString("\(Date().timeIntervalSince1970)", forKey: Self.persistedFailedTimestampKey)

        if totalFailedAttempts >= maxFailedPasscodeLimit {
            switch failedPasscodeAction {
            case .wipeAll:
                executeFullFactorySelfDestruct()
                return true
            case .encryptAndHide:
                SyncStore.shared.cloakAndHideAllLibraries()
                resetFailedCount()
                return false
            }
        }
        return false
    }

    func executeFullFactorySelfDestruct() {
        // 1. Wipe all local Public & Private files, cloaked archives, thumbnails, manifests, and sync configurations
        CloakedArchiveService.shared.wipeAllCloakedArchives()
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
        self.tabEmergencyTapLimit = 3
        self.tabEmergencyAction = .wipeAll
        self.maxFailedPasscodeLimit = 10
        self.failedPasscodeAction = .wipeAll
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
