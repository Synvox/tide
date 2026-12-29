import AppKit
import Foundation
import SwiftUI

@MainActor
public final class AppCoordinator: ObservableObject {
    private static let hotkeyDefaultsKey = "NotchDictate.selectedHotkey"

    @Published public var selectedHotkey: HotkeyOption {
        didSet {
            UserDefaults.standard.set(selectedHotkey.rawValue, forKey: Self.hotkeyDefaultsKey)
            hotkeyMonitor.updateHotkey(selectedHotkey)
            panelController.model.hotkeyBadge = selectedHotkey.shortBadge
        }
    }

    @Published public private(set) var isRecording: Bool = false
    @Published public private(set) var isDemoPreviewActive: Bool = false
    @Published public private(set) var statusSummary: String = "Ready"
    @Published public private(set) var lastTranscript: String = ""

    public let permissions = PermissionsManager()
    public let panelController = NotchPanelController()
    private let speechEngine: any SpeechEngine
    private let hotkeyMonitor: GlobalHotkeyMonitor
    private let textInserter = TextInserter()

    private var dismissTask: Task<Void, Never>?
    private var demoTimer: Timer?
    private var demoTick: Double = 0

    public var engineDisplayName: String {
        speechEngine.displayName
    }

    public init(speechEngine: (any SpeechEngine)? = nil) {
        let savedHotkey = UserDefaults.standard.string(forKey: Self.hotkeyDefaultsKey)
            .flatMap(HotkeyOption.init(rawValue:)) ?? .rightOption
        self.selectedHotkey = savedHotkey
        self.speechEngine = speechEngine ?? SpeechEngineFactory.makeDefaultEngine()
        self.hotkeyMonitor = GlobalHotkeyMonitor(hotkey: savedHotkey)

        panelController.model.hotkeyBadge = savedHotkey.shortBadge
        panelController.model.onOpenPermissions = { [weak self] in
            self?.openFirstMissingPermissionPane()
        }

        hotkeyMonitor.onStartRecording = { [weak self] in
            self?.beginDictation()
        }
        hotkeyMonitor.onStopRecording = { [weak self] in
            self?.endDictation()
        }
        hotkeyMonitor.start()

        if ProcessInfo.processInfo.arguments.contains("--demo-overlay") {
            startDemoPreview()
        }
    }

    public func toggleDemoPreview() {
        if isDemoPreviewActive {
            stopDemoPreview()
        } else {
            startDemoPreview()
        }
    }

    public func startDemoPreview() {
        dismissTask?.cancel()
        isDemoPreviewActive = true
        statusSummary = "Previewing Overlay"
        panelController.model.applyDemoState()
        demoTimer?.invalidate()
        demoTimer = Timer.scheduledTimer(withTimeInterval: 0.09, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isDemoPreviewActive else { return }
                self.demoTick += 0.35
                let wave = 0.42 + 0.35 * sin(self.demoTick) + 0.18 * cos(self.demoTick * 2.3)
                self.panelController.model.pushAudioLevel(CGFloat(max(0.08, min(0.95, wave))))
            }
        }
    }

    public func stopDemoPreview() {
        demoTimer?.invalidate()
        demoTimer = nil
        isDemoPreviewActive = false
        statusSummary = "Ready"
        panelController.model.phase = .hidden
        panelController.model.resetWaveform()
    }

    public func beginDictation() {
        guard !isRecording else { return }
        if isDemoPreviewActive {
            stopDemoPreview()
        }
        dismissTask?.cancel()

        Task { @MainActor [weak self] in
            guard let self else { return }
            self.permissions.refresh()

            // Request Microphone & Speech if not yet determined
            let micOK = await self.permissions.requestMicrophoneIfNeeded()
            let speechOK = await self.permissions.requestSpeechRecognitionIfNeeded()
            self.permissions.refresh()

            if !micOK || !speechOK {
                let missing = self.permissions.snapshot.missingNames
                self.statusSummary = "Permissions needed"
                self.panelController.model.phase = .permissionRequired(missing)
                self.scheduleAutoDismiss(after: 4.5)
                return
            }

            self.isRecording = true
            self.statusSummary = "Listening…"
            self.panelController.model.finalizedTranscript = ""
            self.panelController.model.volatileTranscript = ""
            self.panelController.model.resetWaveform()
            self.panelController.model.phase = .listening

            do {
                try await self.speechEngine.start(
                    onTranscript: { [weak self] update in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            self.panelController.model.finalizedTranscript = update.finalized
                            self.panelController.model.volatileTranscript = update.volatile
                        }
                    },
                    onAudioLevel: { [weak self] level in
                        Task { @MainActor [weak self] in
                            self?.panelController.model.pushAudioLevel(level)
                        }
                    },
                    onStatus: { [weak self] status in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            switch status {
                            case .downloadingModel:
                                self.statusSummary = "Downloading speech model…"
                                self.panelController.model.phase = .downloadingModel
                            case .listening:
                                self.statusSummary = "Listening…"
                                self.panelController.model.phase = .listening
                            case .finalizing:
                                self.statusSummary = "Transcribing…"
                                self.panelController.model.phase = .finalizing
                            case .error(let msg):
                                self.statusSummary = "Error"
                                self.panelController.model.phase = .error(msg)
                            case .idle:
                                break
                            }
                        }
                    }
                )
            } catch {
                self.isRecording = false
                self.statusSummary = "Error"
                self.panelController.model.phase = .error(error.localizedDescription)
                self.scheduleAutoDismiss(after: 3.5)
            }
        }
    }

    public func endDictation() {
        guard isRecording else { return }
        isRecording = false
        statusSummary = "Transcribing…"
        panelController.model.phase = .finalizing

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let text = try await self.speechEngine.stop()
                if text.isEmpty {
                    self.statusSummary = "Ready"
                    self.panelController.model.phase = .hidden
                    return
                }

                self.lastTranscript = text
                let pasted = self.textInserter.insertAtCursor(text)
                if pasted {
                    self.statusSummary = "Ready"
                    self.panelController.model.phase = .inserted(text)
                    self.scheduleAutoDismiss(after: 1.0)
                } else {
                    self.permissions.refresh()
                    self.statusSummary = "Copied (enable Accessibility to auto-paste)"
                    self.panelController.model.phase = .permissionRequired(["Accessibility (text copied to clipboard)"])
                    self.scheduleAutoDismiss(after: 4.0)
                }
            } catch {
                self.statusSummary = "Error"
                self.panelController.model.phase = .error(error.localizedDescription)
                self.scheduleAutoDismiss(after: 3.0)
            }
        }
    }

    public func openFirstMissingPermissionPane() {
        permissions.refresh()
        if !permissions.snapshot.microphoneGranted {
            permissions.openSystemSettings(.microphone)
        } else if !permissions.snapshot.speechGranted {
            permissions.openSystemSettings(.speechRecognition)
        } else if !permissions.snapshot.accessibilityGranted {
            permissions.openSystemSettings(.accessibility)
        }
    }

    private func scheduleAutoDismiss(after seconds: Double) {
        dismissTask?.cancel()
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, let self, !self.isRecording, !self.isDemoPreviewActive else { return }
            self.panelController.model.phase = .hidden
            self.statusSummary = "Ready"
        }
    }

    deinit {
        demoTimer?.invalidate()
        dismissTask?.cancel()
    }
}
