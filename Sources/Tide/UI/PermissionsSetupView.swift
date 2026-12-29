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
                permissionList
                    .padding(.horizontal, 24)
                    .padding(.bottom, 20)
            }

            Divider()

            footer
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
                Text("Enable these macOS permissions to dictate and paste at your cursor.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var permissionList: some View {
        VStack(spacing: 0) {
            PermissionRowView(
                symbolName: "mic.fill",
                title: "Microphone",
                subtitle: "Hear your voice only while you are dictating.",
                hint: nil,
                isGranted: model.snapshot.microphoneGranted,
                buttonTitle: model.snapshot.microphoneStatus == .notDetermined ? "Allow" : "Open Settings",
                isProminent: model.snapshot.microphoneStatus == .notDetermined,
                action: { model.handleMicrophoneAction() }
            )

            Divider()
                .padding(.leading, 52)

            PermissionRowView(
                symbolName: "waveform.and.mic",
                title: "Speech Recognition",
                subtitle: "Transcribe your voice privately on this Mac.",
                hint: nil,
                isGranted: model.snapshot.speechGranted,
                buttonTitle: model.snapshot.speechStatus == .notDetermined ? "Allow" : "Open Settings",
                isProminent: model.snapshot.speechStatus == .notDetermined,
                action: { model.handleSpeechAction() }
            )

            Divider()
                .padding(.leading, 52)

            PermissionRowView(
                symbolName: "hand.raised.fill",
                title: "Accessibility",
                subtitle: "Paste transcribed text wherever your cursor is.",
                hint: model.snapshot.accessibilityGranted
                    ? nil
                    : "Turn on Tide in the list (you may need to click + and add it from ~/Applications).",
                isGranted: model.snapshot.accessibilityGranted,
                buttonTitle: "Open Settings",
                isProminent: false,
                action: { model.handleAccessibilityAction() }
            )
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
            Text("Hold \(model.hotkeyName) to dictate and paste on release · Double-press for hands-free · Esc cancels")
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
