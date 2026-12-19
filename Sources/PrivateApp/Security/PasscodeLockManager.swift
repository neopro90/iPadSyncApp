import Foundation
import LocalAuthentication
import CryptoKit
import UIKit

enum PasscodeTier: Sendable {
    /// Tier 2: App Entry Passcode (required upon opening iPadSync; unlocks Public Library & General Settings)
    case appEntry
    /// Tier 3: Private Library Passcode (independent PIN required to decrypt & view the Private Library tab)
    case privateLibrary
}

@MainActor
final class PasscodeLockManager: ObservableObject {
    static let shared = PasscodeLockManager()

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

    // Tier 2 State
    @Published private(set) var isPasscodeSet: Bool = false
    @Published private(set) var isLocked: Bool = true
    @Published private(set) var pinLength: Int = 4
    @Published private(set) var appFailedAttempts: Int = 0
    @Published private(set) var appCooldownUntil: Date? = nil

    // Tier 3 State (Private Library)
    @Published private(set) var isPrivatePasscodeSet: Bool = false
    @Published private(set) var isPrivateLibraryUnlocked: Bool = false
    @Published private(set) var privatePinLength: Int = 4
    @Published private(set) var privFailedAttempts: Int = 0
    @Published private(set) var privCooldownUntil: Date? = nil

    @Published private(set) var showPrivacyShield: Bool = false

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

    // MARK: - Biometrics (Tier 2 App Entry only; Tier 3 enforces dedicated Private Passcode)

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

    // MARK: - Cooldowns

    func isInCooldown(for tier: PasscodeTier) -> Bool {
        let until = (tier == .appEntry) ? appCooldownUntil : privCooldownUntil
        guard let until = until else { return false }
        return Date() < until
    }

    func remainingCooldownSeconds(for tier: PasscodeTier) -> Int {
        let until = (tier == .appEntry) ? appCooldownUntil : privCooldownUntil
        guard let until = until else { return 0 }
        return max(0, Int(ceil(until.timeIntervalSinceNow)))
    }

    // MARK: - Locking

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

    // MARK: - Tier 2 (App Entry Passcode)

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

    /// Sets Tier-2 App Entry Passcode. Returns an error message if it collides with Tier-3 Private Passcode.
    @discardableResult
    func setAppPasscode(_ pin: String, length: Int) -> String? {
        if isPrivatePasscodeSet && matchesPrivatePasscode(pin) {
            return "Passcode mở ứng dụng (Tầng 2) không được trùng với Passcode Thư viện Riêng tư (Tầng 3)."
        }

        let (salt, digest) = Self.makeSaltedHash(pin: pin)
        KeychainHelper.saveString(salt, forKey: Self.appSaltKey)
        KeychainHelper.saveString(digest, forKey: Self.appHashKey)
        UserDefaults.standard.set(length, forKey: Self.appLengthKey)

        self.pinLength = length
        self.isPasscodeSet = true
        self.appFailedAttempts = 0
        self.appCooldownUntil = nil
        self.isLocked = false
        return nil
    }

    func verifyAndUnlockApp(pin: String) -> Bool {
        guard !isInCooldown(for: .appEntry) else { return false }
        if matchesAppPasscode(pin) {
            appFailedAttempts = 0
            appCooldownUntil = nil
            isLocked = false
            showPrivacyShield = false
            return true
        } else {
            appFailedAttempts += 1
            if appFailedAttempts >= 5 {
                appCooldownUntil = Date().addingTimeInterval(30)
                appFailedAttempts = 0
            }
            return false
        }
    }

    func unlockAppWithBiometrics() async {
        guard canUseBiometrics, !isInCooldown(for: .appEntry) else { return }
        let ctx = LAContext()
        ctx.localizedCancelTitle = "Nhập mã PIN"
        do {
            let ok = try await ctx.evaluatePolicy(
                .deviceOwnerAuthenticationWithBiometrics,
                localizedReason: "Mở ứng dụng iPadSync (Tầng 2)"
            )
            if ok {
                self.appFailedAttempts = 0
                self.appCooldownUntil = nil
                self.isLocked = false
                self.showPrivacyShield = false
            }
        } catch {
            // Fall back to PIN keypad
        }
    }

    // MARK: - Tier 3 (Private Library Passcode)

    /// Sets Tier-3 Private Library Passcode. Must NOT equal Tier-2 App Passcode!
    func setPrivateLibraryPasscode(_ pin: String, length: Int) -> String? {
        if isPasscodeSet && matchesAppPasscode(pin) {
            return "Passcode Thư viện Riêng tư (Tầng 3) bắt buộc phải KHÁC với Passcode mở ứng dụng (Tầng 2)!"
        }

        let (salt, digest) = Self.makeSaltedHash(pin: pin)
        KeychainHelper.saveString(salt, forKey: Self.privSaltKey)
        KeychainHelper.saveString(digest, forKey: Self.privHashKey)
        UserDefaults.standard.set(length, forKey: Self.privLengthKey)

        self.privatePinLength = length
        self.isPrivatePasscodeSet = true
        self.privFailedAttempts = 0
        self.privCooldownUntil = nil
        self.isPrivateLibraryUnlocked = true
        return nil
    }

    func verifyAndUnlockPrivateLibrary(pin: String) -> Bool {
        guard !isInCooldown(for: .privateLibrary) else { return false }
        if matchesPrivatePasscode(pin) {
            privFailedAttempts = 0
            privCooldownUntil = nil
            isPrivateLibraryUnlocked = true
            return true
        } else {
            privFailedAttempts += 1
            if privFailedAttempts >= 5 {
                privCooldownUntil = Date().addingTimeInterval(30)
                privFailedAttempts = 0
            }
            return false
        }
    }

    // MARK: - Crypto Helpers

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
