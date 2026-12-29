import AppKit
import ApplicationServices
import AVFoundation
import Foundation
import Speech

public struct PermissionSnapshot: Equatable, Sendable {
    public let microphoneGranted: Bool
    public let speechGranted: Bool
    public let accessibilityGranted: Bool

    public init(microphoneGranted: Bool, speechGranted: Bool, accessibilityGranted: Bool) {
        self.microphoneGranted = microphoneGranted
        self.speechGranted = speechGranted
        self.accessibilityGranted = accessibilityGranted
    }

    public var allGranted: Bool {
        microphoneGranted && speechGranted && accessibilityGranted
    }

    public var missingNames: [String] {
        var missing: [String] = []
        if !microphoneGranted { missing.append("Microphone") }
        if !speechGranted { missing.append("Speech Recognition") }
        if !accessibilityGranted { missing.append("Accessibility") }
        return missing
    }
}

public enum PermissionPane: String, Sendable {
    case microphone = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
    case speechRecognition = "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition"
    case accessibility = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
}

@MainActor
public protocol PermissionProviding: AnyObject {
    var snapshot: PermissionSnapshot { get }
    func refresh()
    func requestMicrophoneIfNeeded() async -> Bool
    func requestSpeechRecognitionIfNeeded() async -> Bool
    func openSystemSettings(_ pane: PermissionPane)
}

@MainActor
public final class PermissionsManager: ObservableObject, PermissionProviding {
    @Published public private(set) var snapshot: PermissionSnapshot

    public init() {
        self.snapshot = Self.currentSnapshot()
    }

    public static func currentSnapshot() -> PermissionSnapshot {
        let mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        let speech = SFSpeechRecognizer.authorizationStatus() == .authorized
        let ax = AXIsProcessTrusted()
        return PermissionSnapshot(
            microphoneGranted: mic,
            speechGranted: speech,
            accessibilityGranted: ax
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

    public func openSystemSettings(_ pane: PermissionPane) {
        guard let url = URL(string: pane.rawValue) else { return }
        NSWorkspace.shared.open(url)
    }
}
