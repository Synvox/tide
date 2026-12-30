import SwiftUI

public struct PermissionsSetupView: View {
    @ObservedObject var model: PermissionsSetupModel

    public init(model: PermissionsSetupModel) {
        self.model = model
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 24)
                .padding(.top, 22)
                .padding(.bottom, 18)

            if model.isAllGrantedCelebration {
                allGrantedContent
                    .padding(.horizontal, 24)
                    .padding(.bottom, 22)
            } else {
                if let warning = model.hotkeyWarning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 14)
                }
                permissionList
                    .padding(.horizontal, 24)
                    .padding(.bottom, 20)
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                footer
                Text("Default hotkey: Left Option. Change the hotkey anytime from the Tide menu bar menu.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
        }
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var header: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color.accentColor.opacity(0.95),
                                Color.accentColor.opacity(0.68)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Image(systemName: "waveform")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 3) {
                Text("Set up Tide")
                    .font(.title2.weight(.semibold))
                Text(model.hotkeyMonitorUnavailable
                    ? "Tide needs these to detect your hotkey and turn your speech into text."
                    : (model.autoPasteEnabled ? "Tide needs these to hear you, turn speech into text, and paste it for you." : "Tide needs these to hear you and turn your speech into text. Nothing else is required."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var permissionList: some View {
        let required = model.requiredPermissions
        return VStack(spacing: 0) {
            ForEach(Array(required.enumerated()), id: \.element.rawValue) { index, permission in
                if index > 0 {
                    Divider()
                        .padding(.leading, 52)
                }
                row(for: permission)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func row(for permission: RequiredPermission) -> some View {
        switch permission {
        case .microphone:
            PermissionRowView(
                symbolName: "mic.fill",
                title: "Microphone",
                subtitle: "Lets Tide hear your voice, only while you are dictating.",
                hint: nil,
                isGranted: model.snapshot.microphoneGranted,
                buttonTitle: model.snapshot.microphoneStatus == .notDetermined ? "Allow" : "Open Settings",
                isProminent: model.snapshot.microphoneStatus == .notDetermined,
                action: { model.handleMicrophoneAction() }
            )
        case .speechRecognition:
            PermissionRowView(
                symbolName: "waveform.and.mic",
                title: "Speech Recognition",
                subtitle: "Lets your Mac turn your voice into text. It all happens on this Mac.",
                hint: nil,
                isGranted: model.snapshot.speechGranted,
                buttonTitle: model.snapshot.speechStatus == .notDetermined ? "Allow" : "Open Settings",
                isProminent: model.snapshot.speechStatus == .notDetermined,
                action: { model.handleSpeechAction() }
            )
        case .keyboardMonitoring:
            PermissionRowView(
                symbolName: "keyboard",
                title: "Keyboard Monitoring",
                subtitle: "Lets Tide notice when you hold \(model.hotkeyName) while you are using another app.",
                hint: model.snapshot.inputMonitoringGranted
                    ? nil
                    : "Turn on Tide under Input Monitoring. Tide will reconnect automatically; if macOS asks, quit and reopen Tide.",
                isGranted: model.snapshot.inputMonitoringGranted,
                buttonTitle: "Open Settings",
                isProminent: false,
                action: { model.handleKeyboardMonitoringAction() }
            )
        case .accessibility:
            PermissionRowView(
                symbolName: "hand.raised.fill",
                title: "Accessibility",
                subtitle: "Only needed because Auto-paste is on: it lets Tide press ⌘V for you.",
                hint: model.snapshot.accessibilityGranted
                    ? nil
                    : "Turn on Tide in the list. You can turn Auto-paste off in the menu bar to skip this.",
                isGranted: model.snapshot.accessibilityGranted,
                buttonTitle: "Open Settings",
                isProminent: false,
                action: { model.handleAccessibilityAction() }
            )
        }
    }

    private var allGrantedContent: some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 40))
                .foregroundStyle(.green)

            VStack(spacing: 4) {
                Text("You're all set.")
                    .font(.title3.weight(.semibold))
                Text("Hold \(model.hotkeyName) to dictate.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Button("Done") {
                model.dismiss()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 26)
        .padding(.horizontal, 16)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
        )
    }

    private var footer: some View {
        HStack(alignment: .center, spacing: 12) {
            Text("Hold \(model.hotkeyName) to dictate and \(model.autoPasteEnabled ? "paste" : "copy") on release · Double-press for hands-free · Esc cancels")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
        }
    }
}

private struct PermissionRowView: View {
    let symbolName: String
    let title: String
    let subtitle: String
    let hint: String?
    let isGranted: Bool
    let buttonTitle: String
    let isProminent: Bool
    let action: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isGranted ? Color.green.opacity(0.14) : Color.accentColor.opacity(0.12))
                Image(systemName: symbolName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(isGranted ? Color.green : Color.accentColor)
            }
            .frame(width: 30, height: 30)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let hint {
                    Text(hint)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if isGranted {
                Label("Granted", systemImage: "checkmark.circle.fill")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.green)
                    .fixedSize()
            } else if isProminent {
                Button(buttonTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .fixedSize()
            } else {
                Button(buttonTitle, action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }
}
