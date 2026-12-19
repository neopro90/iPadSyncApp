import SwiftUI
import UIKit

struct PasscodeGateView: View {
    @EnvironmentObject private var lockManager: PasscodeLockManager

    let tier: PasscodeTier

    @State private var enteredDigits: String = ""
    @State private var firstSetupPin: String = ""
    @State private var setupStepConfirming: Bool = false
    @State private var selectedSetupLength: Int = 4
    @State private var errorHint: String? = nil
    @State private var shakeOffset: CGFloat = 0
    @State private var didTriggerAutoBio: Bool = false

    init(tier: PasscodeTier = .appEntry) {
        self.tier = tier
    }

    private var isConfigured: Bool {
        tier == .appEntry ? lockManager.isPasscodeSet : lockManager.isPrivatePasscodeSet
    }

    private var configuredLength: Int {
        tier == .appEntry ? lockManager.pinLength : lockManager.privatePinLength
    }

    private var activeTargetLength: Int {
        isConfigured ? configuredLength : selectedSetupLength
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: tier == .appEntry
                    ? [Color(red: 0.07, green: 0.09, blue: 0.16), Color(red: 0.11, green: 0.16, blue: 0.28)]
                    : [Color(red: 0.10, green: 0.06, blue: 0.18), Color(red: 0.22, green: 0.10, blue: 0.34)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 22) {
                Spacer()

                Image(systemName: tierIcon)
                    .font(.system(size: 44))
                    .foregroundColor(.white)

                Text(tierBadgeText)
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.16))
                    .foregroundColor(.white)
                    .cornerRadius(8)

                Text(headerTitle)
                    .font(.title2.weight(.semibold))
                    .foregroundColor(.white)

                Text(subtitleText)
                    .font(.subheadline)
                    .foregroundColor(Color.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)

                if !isConfigured && !setupStepConfirming {
                    Picker("Độ dài PIN", selection: $selectedSetupLength) {
                        Text("PIN 4 số").tag(4)
                        Text("PIN 6 số").tag(6)
                    }
                    .pickerStyle(SegmentedPickerStyle())
                    .frame(width: 220)
                    .onChange(of: selectedSetupLength) { _ in
                        enteredDigits = ""
                        errorHint = nil
                    }
                }

                HStack(spacing: 18) {
                    ForEach(0..<activeTargetLength, id: \.self) { idx in
                        Circle()
                            .fill(idx < enteredDigits.count ? Color.white : Color.white.opacity(0.22))
                            .frame(width: 16, height: 16)
                            .overlay(
                                Circle().stroke(Color.white.opacity(0.55), lineWidth: 1)
                            )
                    }
                }
                .offset(x: shakeOffset)
                .padding(.vertical, 6)

                if let err = errorHint {
                    Text(err)
                        .font(.footnote.weight(.medium))
                        .foregroundColor(Color(red: 1.0, green: 0.50, blue: 0.50))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                } else {
                    Text(" ")
                        .font(.footnote)
                }

                VStack(spacing: 15) {
                    ForEach([[1, 2, 3], [4, 5, 6], [7, 8, 9]], id: \.self) { row in
                        HStack(spacing: 24) {
                            ForEach(row, id: \.self) { num in
                                keypadButton(label: "\(num)") {
                                    appendDigit("\(num)")
                                }
                            }
                        }
                    }

                    HStack(spacing: 24) {
                        if tier == .appEntry && isConfigured && lockManager.canUseBiometrics {
                            Button {
                                Task { await lockManager.unlockAppWithBiometrics() }
                            } label: {
                                Image(systemName: lockManager.biometricTypeDescription == "Face ID" ? "faceid" : "touchid")
                                    .font(.title2)
                                    .foregroundColor(.white)
                                    .frame(width: 72, height: 72)
                                    .background(Color.white.opacity(0.10))
                                    .clipShape(Circle())
                            }
                        } else if !isConfigured && setupStepConfirming {
                            Button {
                                setupStepConfirming = false
                                firstSetupPin = ""
                                enteredDigits = ""
                                errorHint = nil
                            } label: {
                                Text("Đặt lại")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundColor(.white)
                                    .frame(width: 72, height: 72)
                            }
                        } else {
                            Color.clear.frame(width: 72, height: 72)
                        }

                        keypadButton(label: "0") {
                            appendDigit("0")
                        }

                        Button {
                            if !enteredDigits.isEmpty {
                                enteredDigits.removeLast()
                            }
                        } label: {
                            Image(systemName: "delete.left.fill")
                                .font(.title3)
                                .foregroundColor(.white)
                                .frame(width: 72, height: 72)
                        }
                    }
                }

                Spacer()
            }
            .padding()
        }
        .onAppear {
            enteredDigits = ""
            errorHint = nil
            if tier == .appEntry && isConfigured && !didTriggerAutoBio {
                didTriggerAutoBio = true
                Task {
                    await lockManager.unlockAppWithBiometrics()
                }
            }
        }
    }

    private var tierIcon: String {
        switch tier {
        case .appEntry:
            return isConfigured ? "lock.fill" : "key.fill"
        case .privateLibrary:
            return isConfigured ? "lock.shield.fill" : "key.radiowaves.forward.fill"
        }
    }

    private var tierBadgeText: String {
        switch tier {
        case .appEntry:
            return "BẢO MẬT TẦNG 2 • MỞ ỨNG DỤNG"
        case .privateLibrary:
            return "BẢO MẬT TẦNG 3 • KHO MÃ HOÁ AES-256"
        }
    }

    private var headerTitle: String {
        switch tier {
        case .appEntry:
            if isConfigured { return "Nhập Passcode mở iPadSync" }
            return setupStepConfirming ? "Xác nhận Passcode mở App" : "Tạo Passcode mở iPadSync (Tầng 2)"
        case .privateLibrary:
            if isConfigured { return "Mở khoá Thư viện Riêng tư" }
            return setupStepConfirming ? "Xác nhận Passcode Riêng tư" : "Thiết lập Passcode Riêng tư (Tầng 3)"
        }
    }

    private var subtitleText: String {
        if lockManager.isInCooldown(for: tier) {
            return "Nhập sai quá 5 lần. Vui lòng thử lại sau \(lockManager.remainingCooldownSeconds(for: tier)) giây."
        }
        switch tier {
        case .appEntry:
            if isConfigured {
                return "Mở khoá để truy cập Thư viện Công khai và Cài đặt đồng bộ."
            }
            return setupStepConfirming
                ? "Nhập lại mã PIN \(selectedSetupLength) số mở ứng dụng."
                : "Mã PIN này dùng khi mở ứng dụng (chỉ xem được Thư viện Công khai)."
        case .privateLibrary:
            if isConfigured {
                return "Nhập Passcode riêng của Thư viện Riêng tư để giải mã AES-256 và xem ảnh/video ẩn."
            }
            return setupStepConfirming
                ? "Nhập lại mã PIN \(selectedSetupLength) số cho Thư viện Riêng tư."
                : "Bắt buộc đặt KHÁC với Passcode mở ứng dụng để tạo lớp bảo vệ thứ 3 độc lập."
        }
    }

    private func keypadButton(label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 28, weight: .medium, design: .rounded))
                .foregroundColor(.white)
                .frame(width: 72, height: 72)
                .background(Color.white.opacity(0.14))
                .clipShape(Circle())
        }
    }

    private func appendDigit(_ digit: String) {
        if isConfigured && lockManager.isInCooldown(for: tier) {
            errorHint = "Tạm khoá \(lockManager.remainingCooldownSeconds(for: tier))s do nhập sai nhiều lần."
            triggerShake()
            return
        }
        guard enteredDigits.count < activeTargetLength else { return }
        errorHint = nil
        enteredDigits.append(digit)

        if enteredDigits.count == activeTargetLength {
            let candidate = enteredDigits
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                handleCompletePin(candidate)
            }
        }
    }

    private func handleCompletePin(_ candidate: String) {
        if isConfigured {
            let unlocked: Bool
            switch tier {
            case .appEntry:
                unlocked = lockManager.verifyAndUnlockApp(pin: candidate)
            case .privateLibrary:
                unlocked = lockManager.verifyAndUnlockPrivateLibrary(pin: candidate)
            }
            if unlocked {
                enteredDigits = ""
                errorHint = nil
            } else {
                enteredDigits = ""
                errorHint = lockManager.isInCooldown(for: tier)
                    ? "Nhập sai quá 5 lần. Tạm khoá 30 giây."
                    : "Mã Passcode không đúng."
                triggerShake()
            }
        } else {
            if !setupStepConfirming {
                if tier == .privateLibrary && lockManager.isPasscodeSet && lockManager.matchesAppPasscode(candidate) {
                    enteredDigits = ""
                    errorHint = "Mã PIN Riêng tư (Tầng 3) phải KHÁC với mã PIN mở ứng dụng (Tầng 2)!"
                    triggerShake()
                    return
                }
                firstSetupPin = candidate
                enteredDigits = ""
                setupStepConfirming = true
            } else {
                guard candidate == firstSetupPin else {
                    enteredDigits = ""
                    errorHint = "Mã xác nhận không khớp. Hãy thử lại."
                    triggerShake()
                    return
                }
                let errMsg: String?
                switch tier {
                case .appEntry:
                    errMsg = lockManager.setAppPasscode(candidate, length: selectedSetupLength)
                case .privateLibrary:
                    errMsg = lockManager.setPrivateLibraryPasscode(candidate, length: selectedSetupLength)
                }
                if let errMsg = errMsg {
                    enteredDigits = ""
                    firstSetupPin = ""
                    setupStepConfirming = false
                    errorHint = errMsg
                    triggerShake()
                } else {
                    enteredDigits = ""
                    firstSetupPin = ""
                    setupStepConfirming = false
                }
            }
        }
    }

    private func triggerShake() {
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.error)
        withAnimation(.default) { shakeOffset = -14 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.07) {
            withAnimation(.default) { shakeOffset = 14 }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
            withAnimation(.default) { shakeOffset = 0 }
        }
    }
}

struct ChangePasscodeSheetView: View {
    @EnvironmentObject private var lockManager: PasscodeLockManager
    @Environment(\.presentationMode) private var presentationMode

    let tier: PasscodeTier

    @State private var currentPin: String = ""
    @State private var newPin: String = ""
    @State private var confirmPin: String = ""
    @State private var pinLength: Int = 4
    @State private var errorMessage: String? = nil

    private var isAlreadyConfigured: Bool {
        tier == .appEntry ? lockManager.isPasscodeSet : lockManager.isPrivatePasscodeSet
    }

    var body: some View {
        NavigationView {
            Form {
                if isAlreadyConfigured {
                    Section(header: Text("Xác thực mã hiện tại")) {
                        SecureField("Nhập Passcode hiện tại", text: $currentPin)
                            .keyboardType(.numberPad)
                    }
                }

                Section(header: Text(tier == .appEntry ? "Passcode mở App mới (Tầng 2)" : "Passcode Thư viện Riêng tư mới (Tầng 3)")) {
                    Picker("Độ dài mã PIN", selection: $pinLength) {
                        Text("4 chữ số").tag(4)
                        Text("6 chữ số").tag(6)
                    }
                    .pickerStyle(SegmentedPickerStyle())

                    SecureField("Mã PIN mới (\(pinLength) chữ số)", text: $newPin)
                        .keyboardType(.numberPad)
                    SecureField("Nhập lại mã PIN mới", text: $confirmPin)
                        .keyboardType(.numberPad)
                }

                if let err = errorMessage {
                    Section {
                        Text(err)
                            .foregroundColor(.red)
                            .font(.footnote)
                    }
                }
            }
            .navigationTitle(tier == .appEntry ? "Passcode mở App (Tầng 2)" : "Passcode Riêng tư (Tầng 3)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Huỷ") { presentationMode.wrappedValue.dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") { applyChange() }
                }
            }
            .onAppear {
                pinLength = (tier == .appEntry) ? lockManager.pinLength : lockManager.privatePinLength
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private func applyChange() {
        if isAlreadyConfigured {
            let validCurrent = (tier == .appEntry)
                ? lockManager.matchesAppPasscode(currentPin)
                : lockManager.matchesPrivatePasscode(currentPin)
            guard validCurrent else {
                errorMessage = "Mã Passcode hiện tại không chính xác."
                return
            }
        }

        let digitsOnly = newPin.allSatisfy(\.isNumber)
        guard digitsOnly && newPin.count == pinLength else {
            errorMessage = "Mã PIN mới phải gồm đúng \(pinLength) chữ số."
            return
        }
        guard newPin == confirmPin else {
            errorMessage = "Mã PIN xác nhận không khớp."
            return
        }

        let err: String?
        switch tier {
        case .appEntry:
            err = lockManager.setAppPasscode(newPin, length: pinLength)
        case .privateLibrary:
            err = lockManager.setPrivateLibraryPasscode(newPin, length: pinLength)
        }

        if let err = err {
            errorMessage = err
        } else {
            presentationMode.wrappedValue.dismiss()
        }
    }
}

struct PrivacyAppSwitcherShieldView: View {
    var body: some View {
        ZStack {
            Color(red: 0.07, green: 0.08, blue: 0.14)
                .ignoresSafeArea()
            VStack(spacing: 14) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 54))
                    .foregroundColor(.white)
                Text("Đã khoá bảo vệ 3 tầng")
                    .font(.headline)
                    .foregroundColor(.white)
            }
        }
    }
}
