import AppKit
import SwiftUI

@main
struct TideApp: App {
    @StateObject private var coordinator = AppCoordinator()

    var body: some Scene {
        MenuBarExtra {
            MenuBarContentView(coordinator: coordinator)
        } label: {
            Image(nsImage: TideMenuBarIcon.image(recording: coordinator.isRecording))
                .renderingMode(.template)
                .accessibilityLabel("Tide")
        }
        .menuBarExtraStyle(.menu)
    }
}

@MainActor
enum TideMenuBarIcon {
    private static let idle = load("MenuBarIcon")
    private static let recording = load("MenuBarIconRecording")

    static func image(recording isRecording: Bool) -> NSImage {
        isRecording ? recording : idle
    }

    private static func load(_ name: String) -> NSImage {
        let image = (NSImage(named: NSImage.Name(name))?.copy() as? NSImage)
            ?? NSImage(size: NSSize(width: 20, height: 18))
        image.size = NSSize(width: 20, height: 18)
        image.isTemplate = true
        image.accessibilityDescription = "Tide"
        return image
    }
}

struct MenuBarContentView: View {
    @ObservedObject var coordinator: AppCoordinator

    var body: some View {
        Text("Tide — \(coordinator.statusSummary)")
            .onAppear { coordinator.refreshSmartCorrectionAvailability() }
            .font(.headline)
        Text("Engine: \(coordinator.engineDisplayName)")
            .font(.caption)
        Text("Hold \(coordinator.selectedHotkey.shortBadge) or double-tap for hands-free")
            .font(.caption)
        Text(coordinator.autoPasteEnabled ? "Release to paste at your cursor" : "Release to copy, then press ⌘V to paste")
            .font(.caption)

        Divider()

        Menu("Hotkey: \(coordinator.selectedHotkey.shortBadge)") {
            ForEach(HotkeyOption.menuOptions) { option in
                Button {
                    coordinator.selectedHotkey = option
                } label: {
                    if option == coordinator.selectedHotkey {
                        Label(option.menuTitle, systemImage: "checkmark")
                    } else {
                        Text(option.menuTitle)
                    }
                }
            }
        }

        if coordinator.hotkeyMonitorUnavailable {
            Button("Hotkey Unavailable — Set Up Tide…") {
                coordinator.openPermissionsSetup()
            }
        }

        Divider()

        Toggle("Auto-paste (requires Accessibility)", isOn: $coordinator.autoPasteEnabled)

        Toggle("Smart corrections (on-device AI)", isOn: $coordinator.smartCorrectionsEnabled)
            .disabled(!coordinator.smartCorrectionAvailability.isAvailable)
        if let reason = coordinator.smartCorrectionAvailability.reason {
            Text("Smart corrections unavailable: \(reason)")
                .font(.caption)
        }

        Divider()

        // Permissions section
        Button("Set Up Permissions…") {
            coordinator.openPermissionsSetup()
        }

        Menu(permissionsMenuTitle) {
            Button(permissionRow("Microphone", granted: coordinator.permissions.snapshot.microphoneGranted)) {
                coordinator.permissions.openSystemSettings(.microphone)
            }
            Button(permissionRow("Speech Recognition", granted: coordinator.permissions.snapshot.speechGranted)) {
                coordinator.permissions.openSystemSettings(.speechRecognition)
            }
            if coordinator.selectedHotkey.requiresKeyboardMonitoring(monitorUnavailable: coordinator.hotkeyMonitorUnavailable) {
                Button(permissionRow("Keyboard Monitoring", granted: coordinator.permissions.snapshot.inputMonitoringGranted)) {
                    coordinator.permissions.openSystemSettings(.inputMonitoring)
                }
            }
            if coordinator.autoPasteEnabled {
                Button(permissionRow("Accessibility (Auto-paste)", granted: coordinator.permissions.snapshot.accessibilityGranted)) {
                    coordinator.permissions.openSystemSettings(.accessibility)
                }
            }
            Divider()
            Button("Refresh Permission Status") {
                coordinator.refreshPermissionStatus()
            }
        }

        Divider()

        Button(coordinator.isDemoPreviewActive ? "Hide Notch Preview" : "Preview Notch Overlay") {
            coordinator.toggleDemoPreview()
        }

        Divider()

        Button("Quit Tide") {
            coordinator.cancelDictation()
            NSApplication.shared.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    private var permissionsMenuTitle: String {
        !coordinator.hotkeyMonitorUnavailable && coordinator.permissions.snapshot.allRequiredGranted(
            hotkey: coordinator.selectedHotkey,
            autoPasteEnabled: coordinator.autoPasteEnabled
        )
            ? "Permissions: All Granted"
            : "Permissions: Action Needed"
    }

    private func permissionRow(_ name: String, granted: Bool) -> String {
        granted ? "✓ \(name)" : "⚠ \(name) — Open Settings"
    }
}
