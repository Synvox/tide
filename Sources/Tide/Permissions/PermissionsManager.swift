import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import Foundation
import IOKit.hid
import Speech

public enum PermissionStatus: Equatable, Sendable {
    case notDetermined
    case granted
    case denied
}

/// A permission Tide may need. Which ones are required depends on the selected hotkey
/// and whether auto-paste is enabled.
public enum RequiredPermission: String, CaseIterable, Sendable, Equatable {
    case microphone
    case speechRecognition
    case keyboardMonitoring
    case accessibility

    public var displayName: String {
        switch self {
        case .microphone: return "Microphone"
        case .speechRecognition: return "Speech Recognition"
        case .keyboardMonitoring: return "Keyboard Monitoring"
        case .accessibility: return "Accessibility"
        }
    }
}

public struct PermissionSnapshot: Equatable, Sendable {
    public let microphoneStatus: PermissionStatus
    public let speechStatus: PermissionStatus
    public let accessibilityGranted: Bool
    public let inputMonitoringStatus: PermissionStatus

    public var microphoneGranted: Bool {
        microphoneStatus == .granted
    }

    public var speechGranted: Bool {
        speechStatus == .granted
    }

    public var inputMonitoringGranted: Bool {
        inputMonitoringStatus == .granted
    }

    public init(
        microphoneStatus: PermissionStatus,
        speechStatus: PermissionStatus,
        accessibilityGranted: Bool,
        inputMonitoringStatus: PermissionStatus = .notDetermined
    ) {
        self.microphoneStatus = microphoneStatus
        self.speechStatus = speechStatus
        self.accessibilityGranted = accessibilityGranted
        self.inputMonitoringStatus = inputMonitoringStatus
    }

    public init(
        microphoneGranted: Bool,
        speechGranted: Bool,
        accessibilityGranted: Bool,
        inputMonitoringGranted: Bool = false
    ) {
        self.microphoneStatus = microphoneGranted ? .granted : .denied
        self.speechStatus = speechGranted ? .granted : .denied
        self.accessibilityGranted = accessibilityGranted
        self.inputMonitoringStatus = inputMonitoringGranted ? .granted : .denied
    }

    public func isGranted(_ permission: RequiredPermission) -> Bool {
        switch permission {
        case .microphone: return microphoneGranted
        case .speechRecognition: return speechGranted
        case .keyboardMonitoring: return inputMonitoringGranted
        case .accessibility: return accessibilityGranted
        }
    }

    /// The permissions Tide needs for the current configuration.
    /// Microphone and Speech Recognition are always required. Keyboard Monitoring (Input
    /// Monitoring) is only required for hotkeys that listen to global modifier keys, and
    /// Accessibility only when auto-paste is turned on.
    public static func requiredPermissions(
        hotkey: HotkeyOption,
        autoPasteEnabled: Bool
    ) -> [RequiredPermission] {
        var required: [RequiredPermission] = [.microphone, .speechRecognition]
        if hotkey.requiresKeyboardMonitoring(monitorUnavailable: false) {
            required.append(.keyboardMonitoring)
        }
        if autoPasteEnabled {
            required.append(.accessibility)
        }
        return required
    }

    public func missingRequired(hotkey: HotkeyOption, autoPasteEnabled: Bool) -> [RequiredPermission] {
        Self.requiredPermissions(hotkey: hotkey, autoPasteEnabled: autoPasteEnabled)
            .filter { !isGranted($0) }
    }

    public func allRequiredGranted(hotkey: HotkeyOption, autoPasteEnabled: Bool) -> Bool {
        missingRequired(hotkey: hotkey, autoPasteEnabled: autoPasteEnabled).isEmpty
    }

    /// Names of missing dictation permissions (microphone / speech), used by the notch message.
    public var missingNames: [String] {
        var missing: [String] = []
        if !microphoneGranted { missing.append("Microphone") }
        if !speechGranted { missing.append("Speech Recognition") }
        return missing
    }

    /// Permissions needed to start dictation itself (the microphone and speech model).
    public var canDictate: Bool {
        microphoneGranted && speechGranted
    }
}

public enum PermissionPane: String, Sendable {
    case microphone = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
    case speechRecognition = "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition"
    case accessibility = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    case inputMonitoring = "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
}

@MainActor
public protocol PermissionProviding: AnyObject {
    var snapshot: PermissionSnapshot { get }
    func refresh()
    func requestMicrophoneIfNeeded() async -> Bool
    func requestSpeechRecognitionIfNeeded() async -> Bool
    func promptAccessibility()
    func requestInputMonitoring()
    func openSystemSettings(_ pane: PermissionPane)
}

@MainActor
public final class PermissionsManager: ObservableObject, PermissionProviding {
    @Published public private(set) var snapshot: PermissionSnapshot

    public init() {
        self.snapshot = Self.currentSnapshot()
    }

    public static func currentSnapshot() -> PermissionSnapshot {
        let micStatus: PermissionStatus
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            micStatus = .granted
        case .notDetermined:
            micStatus = .notDetermined
        case .denied, .restricted:
            micStatus = .denied
        @unknown default:
            micStatus = .denied
        }

        let speechStatus: PermissionStatus
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            speechStatus = .granted
        case .notDetermined:
            speechStatus = .notDetermined
        case .denied, .restricted:
            speechStatus = .denied
        @unknown default:
            speechStatus = .denied
        }

        let listenStatus: PermissionStatus
        if CGPreflightListenEventAccess() {
            listenStatus = .granted
        } else {
            switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
            case kIOHIDAccessTypeGranted:
                listenStatus = .granted
            case kIOHIDAccessTypeDenied:
                listenStatus = .denied
            default:
                listenStatus = .notDetermined
            }
        }

        return PermissionSnapshot(
            microphoneStatus: micStatus,
            speechStatus: speechStatus,
            accessibilityGranted: AXIsProcessTrusted(),
            inputMonitoringStatus: listenStatus
        )
    }

    public func refresh() {
        snapshot = Self.currentSnapshot()
    }

    public func requestMicrophoneIfNeeded() async -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .authorized:
            refresh()
            return true
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            refresh()
            return granted
        default:
            refresh()
            return false
        }
    }

    public func requestSpeechRecognitionIfNeeded() async -> Bool {
        let status = SFSpeechRecognizer.authorizationStatus()
        switch status {
        case .authorized:
            refresh()
            return true
        case .notDetermined:
            let newStatus: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { cont in
                SFSpeechRecognizer.requestAuthorization { auth in
                    cont.resume(returning: auth)
                }
            }
            refresh()
            return newStatus == .authorized
        default:
            refresh()
            return false
        }
    }

    public func promptAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        refresh()
    }

    /// Asks macOS for Input Monitoring. Never asks for Accessibility.
    public func requestInputMonitoring() {
        if !CGPreflightListenEventAccess() {
            _ = CGRequestListenEventAccess()
        }
        refresh()
    }

    public func openSystemSettings(_ pane: PermissionPane) {
        guard let url = URL(string: pane.rawValue) else { return }
        NSWorkspace.shared.open(url)
    }
}
