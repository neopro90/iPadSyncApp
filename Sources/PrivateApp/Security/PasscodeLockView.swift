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
            Color(red: 0.08, green: 0.09, blue: 0.13)
                .ignoresSafeArea()

            VStack(spacing: 22) {
                Spacer()

                Image(systemName: "lock.fill")
                    .font(.system(size: 34))
                    .foregroundColor(.white)

                Text(minimalPromptTitle)
                    .font(.title3.weight(.medium))
                    .foregroundColor(.white)

                if !isConfigured && !setupStepConfirming {
                    Picker("Độ dài", selection: $selectedSetupLength) {
                        Text("4 số").tag(4)
                        Text("6 số").tag(6)
                    }
                    .pickerStyle(SegmentedPickerStyle())
                    .frame(width: 180)
                    .onChange(of: selectedSetupLength) { _ in
                        enteredDigits = ""
                        errorHint = nil
                    }
                }

                HStack(spacing: 18) {
                    ForEach(0..<activeTargetLength, id: \.self) { idx in
                        Circle()
                            .fill(idx < enteredDigits.count ? Color.white : Color.white.opacity(0.2))
                            .frame(width: 15, height: 15)
                            .overlay(
                                Circle().stroke(Color.white.opacity(0.55), lineWidth: 1)
                            )
                    }
                }
                .offset(x: shakeOffset)
                .padding(.vertical, 6)

                if let err = errorHint {
                    Text(err)
                        .font(.footnote)
                        .foregroundColor(Color(red: 1.0, green: 0.48, blue: 0.48))
                } else {
                    Text(" ")
                        .font(.footnote)
                }

                VStack(spacing: 16) {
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
                                Text("Nhập lại")
                                    .font(.footnote)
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

    private var minimalPromptTitle: String {
        if isConfigured {
            return "Nhập Passcode"
        }
        return setupStepConfirming ? "Xác nhận Passcode" : "Đặt Passcode"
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
                if isConfigured {
                    errorHint = "Passcode không đúng"
                    triggerShake()
                } else {
                    // 10th wrong attempt triggered full factory reset!
                    errorHint = nil
                    firstSetupPin = ""
                    setupStepConfirming = false
                }
            }
        } else {
            if !setupStepConfirming {
                if tier == .privateLibrary && lockManager.isPasscodeSet && lockManager.matchesAppPasscode(candidate) {
                    enteredDigits = ""
                    errorHint = "Không được trùng Passcode đã đặt"
                    triggerShake()
                    return
                }
                firstSetupPin = candidate
                enteredDigits = ""
                setupStepConfirming = true
            } else {
                guard candidate == firstSetupPin else {
                    enteredDigits = ""
                    errorHint = "Passcode không khớp"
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
                if errMsg != nil {
                    enteredDigits = ""
                    firstSetupPin = ""
                    setupStepConfirming = false
                    errorHint = "Không được trùng Passcode đã đặt"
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
                    Section {
                        SecureField("Passcode hiện tại", text: $currentPin)
                            .keyboardType(.numberPad)
                    }
                }

                Section {
                    Picker("Độ dài", selection: $pinLength) {
                        Text("4 số").tag(4)
                        Text("6 số").tag(6)
                    }
                    .pickerStyle(SegmentedPickerStyle())

                    SecureField("Passcode mới (\(pinLength) số)", text: $newPin)
                        .keyboardType(.numberPad)
                    SecureField("Xác nhận Passcode mới", text: $confirmPin)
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
            .navigationTitle("Đổi Passcode")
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
                let wiped = lockManager.recordFailedAttemptAndCheckWipe()
                if wiped {
                    presentationMode.wrappedValue.dismiss()
                } else {
                    errorMessage = "Passcode hiện tại không đúng."
                }
                return
            }
            lockManager.markSuccessfulVerification()
        }

        let digitsOnly = newPin.allSatisfy(\.isNumber)
        guard digitsOnly && newPin.count == pinLength else {
            errorMessage = "Passcode phải gồm đúng \(pinLength) chữ số."
            return
        }
        guard newPin == confirmPin else {
            errorMessage = "Passcode xác nhận không khớp."
            return
        }

        let err: String?
        switch tier {
        case .appEntry:
            err = lockManager.setAppPasscode(newPin, length: pinLength)
        case .privateLibrary:
            err = lockManager.setPrivateLibraryPasscode(newPin, length: pinLength)
        }

        if err != nil {
            errorMessage = "Không được đặt trùng với Passcode còn lại."
        } else {
            presentationMode.wrappedValue.dismiss()
        }
    }
}

struct PrivacyAppSwitcherShieldView: View {
    var body: some View {
        ZStack {
            Color(red: 0.08, green: 0.09, blue: 0.13)
                .ignoresSafeArea()
            Image(systemName: "lock.fill")
                .font(.system(size: 44))
                .foregroundColor(.white)
        }
    }
}
