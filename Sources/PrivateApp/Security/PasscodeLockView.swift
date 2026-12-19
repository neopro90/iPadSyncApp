import SwiftUI
import UIKit

struct PasscodeGateView: View {
    @EnvironmentObject private var lockManager: PasscodeLockManager

    @State private var enteredDigits: String = ""
    @State private var firstSetupPin: String = ""
    @State private var setupStepConfirming: Bool = false
    @State private var selectedSetupLength: Int = 4
    @State private var errorHint: String? = nil
    @State private var shakeOffset: CGFloat = 0
    @State private var didTriggerAutoBio: Bool = false

    private var activeTargetLength: Int {
        lockManager.isPasscodeSet ? lockManager.pinLength : selectedSetupLength
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.07, green: 0.08, blue: 0.14),
                    Color(red: 0.12, green: 0.15, blue: 0.26)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 26) {
                Spacer()

                Image(systemName: lockManager.isPasscodeSet ? "lock.shield.fill" : "key.fill")
                    .font(.system(size: 46))
                    .foregroundColor(.white)
                    .padding(.bottom, 4)

                Text(headerTitle)
                    .font(.title2.weight(.semibold))
                    .foregroundColor(.white)

                Text(subtitleText)
                    .font(.subheadline)
                    .foregroundColor(Color.white.opacity(0.72))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)

                if !lockManager.isPasscodeSet && !setupStepConfirming {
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

                // PIN Dots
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
                .padding(.vertical, 8)

                if let err = errorHint {
                    Text(err)
                        .font(.footnote.weight(.medium))
                        .foregroundColor(Color(red: 1.0, green: 0.45, blue: 0.45))
                } else {
                    Text(" ")
                        .font(.footnote)
                }

                // Numeric Keypad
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
                        if lockManager.isPasscodeSet && lockManager.canUseBiometrics {
                            Button {
                                Task { await lockManager.unlockWithBiometrics() }
                            } label: {
                                Image(systemName: lockManager.biometricTypeDescription == "Face ID" ? "faceid" : "touchid")
                                    .font(.title2)
                                    .foregroundColor(.white)
                                    .frame(width: 74, height: 74)
                                    .background(Color.white.opacity(0.10))
                                    .clipShape(Circle())
                            }
                        } else if !lockManager.isPasscodeSet && setupStepConfirming {
                            Button {
                                setupStepConfirming = false
                                firstSetupPin = ""
                                enteredDigits = ""
                                errorHint = nil
                            } label: {
                                Text("Đặt lại")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundColor(.white)
                                    .frame(width: 74, height: 74)
                            }
                        } else {
                            Color.clear.frame(width: 74, height: 74)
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
                                .frame(width: 74, height: 74)
                        }
                    }
                }
                .padding(.top, 6)

                Spacer()
            }
            .padding()
        }
        .onAppear {
            if lockManager.isPasscodeSet && !didTriggerAutoBio {
                didTriggerAutoBio = true
                Task {
                    await lockManager.unlockWithBiometrics()
                }
            }
        }
    }

    private var headerTitle: String {
        if lockManager.isPasscodeSet {
            return "Nhập Passcode để mở Ảnh"
        }
        return setupStepConfirming ? "Xác nhận lại mã Passcode" : "Tạo mã Passcode bảo vệ"
    }

    private var subtitleText: String {
        if lockManager.isPasscodeSet {
            if lockManager.isInCooldown {
                return "Nhập sai quá 5 lần. Vui lòng thử lại sau \(lockManager.remainingCooldownSeconds) giây."
            }
            return "Dữ liệu riêng tư được ẩn hoàn toàn khỏi ứng dụng Ảnh & Tệp bên ngoài."
        }
        return setupStepConfirming
            ? "Nhập lại mã PIN \(selectedSetupLength) số bạn vừa chọn."
            : "Thiết lập mã PIN cho lần đầu sử dụng để bảo vệ kho ảnh riêng tư trên iPad."
    }

    private func keypadButton(label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 28, weight: .medium, design: .rounded))
                .foregroundColor(.white)
                .frame(width: 74, height: 74)
                .background(Color.white.opacity(0.14))
                .clipShape(Circle())
        }
    }

    private func appendDigit(_ digit: String) {
        if lockManager.isPasscodeSet && lockManager.isInCooldown {
            errorHint = "Tạm khoá \(lockManager.remainingCooldownSeconds)s do nhập sai nhiều lần."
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
        if lockManager.isPasscodeSet {
            if lockManager.verifyAndUnlock(pin: candidate) {
                enteredDigits = ""
                errorHint = nil
            } else {
                enteredDigits = ""
                errorHint = lockManager.isInCooldown
                    ? "Nhập sai quá 5 lần. Tạm khoá 30 giây."
                    : "Mã Passcode không đúng. Vui lòng thử lại."
                triggerShake()
            }
        } else {
            if !setupStepConfirming {
                firstSetupPin = candidate
                enteredDigits = ""
                setupStepConfirming = true
            } else {
                if candidate == firstSetupPin {
                    lockManager.setNewPasscode(candidate, length: selectedSetupLength)
                    enteredDigits = ""
                    firstSetupPin = ""
                    setupStepConfirming = false
                } else {
                    enteredDigits = ""
                    errorHint = "Mã xác nhận không khớp. Hãy thử lại."
                    triggerShake()
                }
            }
        }
    }

    private func triggerShake() {
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.error)
        withAnimation(.default) {
            shakeOffset = -14
        }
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

    @State private var currentPin: String = ""
    @State private var newPin: String = ""
    @State private var confirmPin: String = ""
    @State private var pinLength: Int = 4
    @State private var errorMessage: String? = nil

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Xác thực hiện tại")) {
                    SecureField("Nhập Passcode hiện tại", text: $currentPin)
                        .keyboardType(.numberPad)
                }

                Section(header: Text("Mã Passcode mới")) {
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
            .navigationTitle("Đổi mã Passcode")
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
                pinLength = lockManager.pinLength
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private func applyChange() {
        guard lockManager.verifyCurrentPasscode(currentPin) else {
            errorMessage = "Mã Passcode hiện tại không chính xác."
            return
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
        lockManager.setNewPasscode(newPin, length: pinLength)
        presentationMode.wrappedValue.dismiss()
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
                Text("Đã khoá bảo vệ riêng tư")
                    .font(.headline)
                    .foregroundColor(.white)
            }
        }
    }
}
