import Foundation
import LocalAuthentication
import CryptoKit
import UIKit

@MainActor
final class PasscodeLockManager: ObservableObject {
    static let shared = PasscodeLockManager()

    private static let hashKey = "vault_passcode_sha256_v2"
    private static let saltKey = "vault_passcode_salt_v2"
    private static let lengthKey = "vault_passcode_length_v2"
    private static let biometricsKey = "vault_biometrics_enabled_v2"

    @Published private(set) var isPasscodeSet: Bool = false
    @Published private(set) var isLocked: Bool = true
    @Published private(set) var showPrivacyShield: Bool = false
    @Published private(set) var pinLength: Int = 4
    @Published private(set) var failedAttempts: Int = 0
    @Published private(set) var cooldownUntil: Date? = nil

    @Published var biometricsEnabled: Bool {
        didSet {
            UserDefaults.standard.set(biometricsEnabled, forKey: Self.biometricsKey)
        }
    }

    private init() {
        let savedBio = UserDefaults.standard.object(forKey: Self.biometricsKey) as? Bool
        self.biometricsEnabled = savedBio ?? true

        let savedLen = UserDefaults.standard.integer(forKey: Self.lengthKey)
        self.pinLength = (savedLen == 6) ? 6 : 4

        let existingHash = KeychainHelper.loadString(forKey: Self.hashKey)
        self.isPasscodeSet = (existingHash != nil && !(existingHash?.isEmpty ?? true))
        self.isLocked = true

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

    var isInCooldown: Bool {
        guard let until = cooldownUntil else { return false }
        return Date() < until
    }

    var remainingCooldownSeconds: Int {
        guard let until = cooldownUntil else { return 0 }
        return max(0, Int(ceil(until.timeIntervalSinceNow)))
    }

    func lockImmediately() {
        guard isPasscodeSet else { return }
        isLocked = true
    }

    func setNewPasscode(_ pin: String, length: Int) {
        var saltBytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, saltBytes.count, &saltBytes)
        let salt = Data(saltBytes).base64EncodedString()
        let digest = Self.computeHash(pin: pin, salt: salt)

        KeychainHelper.saveString(salt, forKey: Self.saltKey)
        KeychainHelper.saveString(digest, forKey: Self.hashKey)
        UserDefaults.standard.set(length, forKey: Self.lengthKey)

        self.pinLength = length
        self.isPasscodeSet = true
        self.failedAttempts = 0
        self.cooldownUntil = nil
        self.isLocked = false
    }

    func verifyAndUnlock(pin: String) -> Bool {
        guard !isInCooldown else { return false }
        guard let salt = KeychainHelper.loadString(forKey: Self.saltKey),
              let expected = KeychainHelper.loadString(forKey: Self.hashKey) else {
            return false
        }
        let actual = Self.computeHash(pin: pin, salt: salt)
        if actual == expected {
            failedAttempts = 0
            cooldownUntil = nil
            isLocked = false
            showPrivacyShield = false
            return true
        } else {
            failedAttempts += 1
            if failedAttempts >= 5 {
                cooldownUntil = Date().addingTimeInterval(30)
                failedAttempts = 0
            }
            return false
        }
    }

    func verifyCurrentPasscode(_ pin: String) -> Bool {
        guard let salt = KeychainHelper.loadString(forKey: Self.saltKey),
              let expected = KeychainHelper.loadString(forKey: Self.hashKey) else {
            return false
        }
        return Self.computeHash(pin: pin, salt: salt) == expected
    }

    func unlockWithBiometrics() async {
        guard canUseBiometrics, !isInCooldown else { return }
        let ctx = LAContext()
        ctx.localizedCancelTitle = "Nhập mã PIN"
        do {
            let ok = try await ctx.evaluatePolicy(
                .deviceOwnerAuthenticationWithBiometrics,
                localizedReason: "Mở khoá thư viện ảnh riêng tư iPadSync"
            )
            if ok {
                self.failedAttempts = 0
                self.cooldownUntil = nil
                self.isLocked = false
                self.showPrivacyShield = false
            }
        } catch {
            // Fall back to numeric keypad silently
        }
    }

    private static func computeHash(pin: String, salt: String) -> String {
        let input = Data("\(salt)::\(pin)".utf8)
        let digest = SHA256.hash(data: input)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
