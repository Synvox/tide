import AppKit
import SwiftUI

@main
struct TideApp: App {
    @StateObject private var coordinator = AppCoordinator()

    var body: some Scene {
        MenuBarExtra {
            MenuBarContentView(coordinator: coordinator)
        } label: {
            Image(systemName: coordinator.isRecording ? "waveform.circle.fill" : "waveform")
                .symbolRenderingMode(.hierarchical)
        }
        .menuBarExtraStyle(.menu)
    }
}

struct MenuBarContentView: View {
    @ObservedObject var coordinator: AppCoordinator

    var body: some View {
        Text("Tide — \(coordinator.statusSummary)")
            .font(.headline)
        Text("Engine: \(coordinator.engineDisplayName)")
            .font(.caption)
        Text("Hold \(coordinator.selectedHotkey.shortBadge) or double-tap for hands-free")
            .font(.caption)

        Divider()

        Menu("Hotkey: \(coordinator.selectedHotkey.shortBadge)") {
            ForEach(HotkeyOption.allCases) { option in
                Button {
                    coordinator.selectedHotkey = option
                } label: {
                    if option == coordinator.selectedHotkey {
                        Label(option.displayName, systemImage: "checkmark")
                    } else {
                        Text(option.displayName)
                    }
                }
            }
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
            Button(permissionRow("Accessibility (Auto-Paste)", granted: coordinator.permissions.snapshot.accessibilityGranted)) {
                coordinator.permissions.promptAccessibility()
                coordinator.permissions.openSystemSettings(.accessibility)
            }
            Divider()
            Button("Refresh Permission Status") {
                coordinator.permissions.refresh()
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
        coordinator.permissions.snapshot.allGranted
            ? "Permissions: All Granted"
            : "Permissions: Action Needed"
    }

    private func permissionRow(_ name: String, granted: Bool) -> String {
        granted ? "✓ \(name)" : "⚠ \(name) — Open Settings"
    }
}
