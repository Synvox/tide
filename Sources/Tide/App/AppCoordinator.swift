import AppKit
import Foundation
import SwiftUI

public enum DictationSessionState: Equatable, Sendable {
    case idle
    case starting(UUID)
    case listening(UUID)
    case stopping(UUID)
}

@MainActor
public final class AppCoordinator: ObservableObject {
    private static let hotkeyDefaultsKey = "Tide.selectedHotkey"

    @Published public var selectedHotkey: HotkeyOption {
        didSet {
            UserDefaults.standard.set(selectedHotkey.rawValue, forKey: Self.hotkeyDefaultsKey)
            hotkeyMonitor.updateHotkey(selectedHotkey)
            panelController.model.hotkeyBadge = selectedHotkey.shortBadge
            permissionsSetupModel.hotkeyName = selectedHotkey.plainName
        }
    }

    @Published public private(set) var isRecording: Bool = false
    @Published public private(set) var isHandsFreeLocked: Bool = false
    @Published public private(set) var isDemoPreviewActive: Bool = false
    @Published public private(set) var statusSummary: String = "Ready"
    @Published public private(set) var lastTranscript: String = ""
    public private(set) var sessionState: DictationSessionState = .idle

    public let permissions: PermissionsManager
    private let permissionProvider: any PermissionProviding
    public let permissionsSetupModel: PermissionsSetupModel
    private let permissionsWindowController: PermissionsSetupWindowController?
    public let panelController: NotchPanelController
    private let speechEngine: any SpeechEngine
    private let hotkeyMonitor: GlobalHotkeyMonitor
    private let textInserter: any TextInserting

    private var activeSessionTask: Task<Void, Never>?
    private var stopRequestedDuringStart: Bool = false
    private var cancelRequestedDuringStart: Bool = false
    private var pendingRestartAfterStop: Bool = false
    private var dismissTask: Task<Void, Never>?
    private var demoTimer: Timer?
    private var demoTick: Double = 0
    private var terminateObserver: NSObjectProtocol?

    public var engineDisplayName: String {
        speechEngine.displayName
    }

    public init(
        speechEngine: (any SpeechEngine)? = nil,
        permissionProvider: (any PermissionProviding)? = nil,
        textInserter: (any TextInserting)? = nil,
        panelController: NotchPanelController? = nil,
        startHotkeyMonitor: Bool = true,
        autoPresentPermissionsOnLaunch: Bool? = nil
    ) {
        let savedHotkey = UserDefaults.standard.string(forKey: Self.hotkeyDefaultsKey)
            .flatMap(HotkeyOption.init(rawValue:)) ?? .rightOption
        self.selectedHotkey = savedHotkey
        let defaultPermissions = PermissionsManager()
        let resolvedPermissions = permissionProvider ?? defaultPermissions
        self.permissions = defaultPermissions
        self.permissionProvider = resolvedPermissions
        let setupModel = PermissionsSetupModel(
            permissionProvider: resolvedPermissions,
            hotkeyName: savedHotkey.plainName
        )
        self.permissionsSetupModel = setupModel
        let isRunningTests = NSClassFromString("XCTestCase") != nil
        self.permissionsWindowController = isRunningTests ? nil : PermissionsSetupWindowController(model: setupModel)
        self.panelController = panelController ?? NotchPanelController()
        self.speechEngine = speechEngine ?? SpeechEngineFactory.makeDefaultEngine()
        self.textInserter = textInserter ?? TextInserter()
        self.hotkeyMonitor = GlobalHotkeyMonitor(hotkey: savedHotkey)

        self.panelController.model.hotkeyBadge = savedHotkey.shortBadge
        self.panelController.model.onOpenPermissions = { [weak self] in
            self?.openPermissionsSetup()
        }

        hotkeyMonitor.onStartRecording = { [weak self] in
            self?.beginDictation()
        }
        hotkeyMonitor.onLockHandsFree = { [weak self] in
            self?.lockHandsFree()
        }
        hotkeyMonitor.onStopRecording = { [weak self] in
            self?.endDictation()
        }
        hotkeyMonitor.onCancelRecording = { [weak self] in
            self?.cancelDictation()
        }
        if startHotkeyMonitor {
            hotkeyMonitor.start()
        }

        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.cancelDictation()
            }
        }

        let shouldAutoPresent = autoPresentPermissionsOnLaunch ?? !isRunningTests
        if ProcessInfo.processInfo.arguments.contains("--demo-overlay") {
            startDemoPreview()
        } else if shouldAutoPresent {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.evaluateLaunchPermissionsSetup()
            }
        }
    }

    @discardableResult
    public func evaluateLaunchPermissionsSetup() -> Bool {
        permissionsSetupModel.evaluateLaunchPresentation()
    }

    public func openPermissionsSetup() {
        permissionsSetupModel.present()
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
        panelController.model.isHandsFree = false
        panelController.model.phase = .hidden
        panelController.model.resetWaveform()
    }

    public func beginDictation() {
        switch sessionState {
        case .starting, .listening:
            return
        case .stopping:
            pendingRestartAfterStop = true
            return
        case .idle:
            break
        }

        if isDemoPreviewActive {
            stopDemoPreview()
        }
        dismissTask?.cancel()

        let sessionID = UUID()
        sessionState = .starting(sessionID)
        stopRequestedDuringStart = false
        cancelRequestedDuringStart = false
        pendingRestartAfterStop = false
        isRecording = true
        isHandsFreeLocked = false
        statusSummary = "Starting…"
        panelController.model.isHandsFree = false
        panelController.model.finalizedTranscript = ""
        panelController.model.volatileTranscript = ""
        panelController.model.resetWaveform()
        panelController.model.phase = .starting

        activeSessionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runStartSession(sessionID: sessionID)
        }
    }

    public func lockHandsFree() {
        switch sessionState {
        case .starting, .listening:
            isHandsFreeLocked = true
            panelController.model.isHandsFree = true
            if case .listening = sessionState {
                statusSummary = "Listening (Hands-Free)…"
            }
        case .idle, .stopping:
            break
        }
    }

    public func endDictation() {
        switch sessionState {
        case .idle:
            return
        case .stopping:
            pendingRestartAfterStop = false
            return
        case .starting(let sessionID):
            stopRequestedDuringStart = true
            cancelRequestedDuringStart = false
            isRecording = false
            isHandsFreeLocked = false
            panelController.model.isHandsFree = false
            statusSummary = "Transcribing…"
            panelController.model.phase = .finalizing
            let startTask = activeSessionTask
            startTask?.cancel()
            sessionState = .stopping(sessionID)
            activeSessionTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await startTask?.value
                await self.speechEngine.cancel()
                self.finishStoppingSession(
                    sessionID: sessionID,
                    nextPhase: .hidden,
                    nextStatus: "Ready",
                    autoDismissAfter: nil
                )
            }
        case .listening(let sessionID):
            sessionState = .stopping(sessionID)
            isRecording = false
            isHandsFreeLocked = false
            panelController.model.isHandsFree = false
            statusSummary = "Transcribing…"
            panelController.model.phase = .finalizing

            activeSessionTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.runStopAndPaste(sessionID: sessionID)
            }
        }
    }

    public func cancelDictation() {
        pendingRestartAfterStop = false
        switch sessionState {
        case .idle:
            return
        case .stopping:
            return
        case .starting(let sessionID), .listening(let sessionID):
            cancelRequestedDuringStart = true
            stopRequestedDuringStart = false
            isRecording = false
            isHandsFreeLocked = false
            panelController.model.isHandsFree = false
            let previousTask = activeSessionTask
            previousTask?.cancel()
            sessionState = .stopping(sessionID)
            statusSummary = "Ready"
            panelController.model.phase = .hidden
            panelController.model.resetWaveform()

            activeSessionTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await previousTask?.value
                await self.speechEngine.cancel()
                self.finishStoppingSession(
                    sessionID: sessionID,
                    nextPhase: .hidden,
                    nextStatus: "Ready",
                    autoDismissAfter: nil
                )
            }
        }
    }

    private func runStartSession(sessionID: UUID) async {
        permissionProvider.refresh()

        // Request Microphone & Speech only on press when not yet determined
        let micOK = await permissionProvider.requestMicrophoneIfNeeded()
        if !isActiveStart(sessionID) { return }

        let speechOK = await permissionProvider.requestSpeechRecognitionIfNeeded()
        permissionProvider.refresh()
        if !isActiveStart(sessionID) { return }

        if !micOK || !speechOK {
            let missing = permissionProvider.snapshot.missingNames
            sessionState = .idle
            activeSessionTask = nil
            isRecording = false
            isHandsFreeLocked = false
            panelController.model.isHandsFree = false
            hotkeyMonitor.resetState()
            statusSummary = "Permissions needed"
            panelController.model.phase = .permissionRequired(missing)
            scheduleAutoDismiss(after: 4.5)
            openPermissionsSetup()
            return
        }

        do {
            try await speechEngine.start(
                onTranscript: { [weak self] update in
                    Task { @MainActor [weak self] in
                        guard let self, self.isOwningSession(sessionID) else { return }
                        self.panelController.model.finalizedTranscript = update.finalized
                        self.panelController.model.volatileTranscript = update.volatile
                    }
                },
                onAudioLevel: { [weak self] level in
                    Task { @MainActor [weak self] in
                        guard let self, self.isOwningSession(sessionID) else { return }
                        self.panelController.model.pushAudioLevel(level)
                    }
                },
                onStatus: { [weak self] status in
                    Task { @MainActor [weak self] in
                        guard let self, self.isOwningSession(sessionID) else { return }
                        switch status {
                        case .starting:
                            self.statusSummary = "Starting…"
                            self.panelController.model.phase = .starting
                        case .downloadingModel:
                            self.statusSummary = "Downloading speech model…"
                            self.panelController.model.phase = .downloadingModel
                        case .listening:
                            self.statusSummary = self.isHandsFreeLocked ? "Listening (Hands-Free)…" : "Listening…"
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

            if !isActiveStart(sessionID) {
                await speechEngine.cancel()
                return
            }

            sessionState = .listening(sessionID)
            activeSessionTask = nil
            statusSummary = isHandsFreeLocked ? "Listening (Hands-Free)…" : "Listening…"
            panelController.model.phase = .listening
        } catch is CancellationError {
            await speechEngine.cancel()
            if case .starting(sessionID) = sessionState {
                sessionState = .idle
                activeSessionTask = nil
                isRecording = false
                isHandsFreeLocked = false
                panelController.model.isHandsFree = false
                panelController.model.phase = .hidden
                statusSummary = "Ready"
            }
        } catch {
            await speechEngine.cancel()
            if case .starting(sessionID) = sessionState {
                sessionState = .idle
                activeSessionTask = nil
                isRecording = false
                isHandsFreeLocked = false
                panelController.model.isHandsFree = false
                hotkeyMonitor.resetState()
                statusSummary = "Error"
                panelController.model.phase = .error(error.localizedDescription)
                scheduleAutoDismiss(after: 3.5)
            }
        }
    }

    private func runStopAndPaste(sessionID: UUID) async {
        do {
            let text = try await speechEngine.stop()
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                finishStoppingSession(
                    sessionID: sessionID,
                    nextPhase: .hidden,
                    nextStatus: "Ready",
                    autoDismissAfter: nil
                )
                return
            }

            lastTranscript = trimmed
            let pasted = textInserter.insertAtCursor(trimmed)
            if pasted {
                finishStoppingSession(
                    sessionID: sessionID,
                    nextPhase: .inserted(trimmed),
                    nextStatus: "Ready",
                    autoDismissAfter: 1.0
                )
            } else {
                permissionProvider.refresh()
                finishStoppingSession(
                    sessionID: sessionID,
                    nextPhase: .permissionRequired(["Accessibility (text copied to clipboard)"]),
                    nextStatus: "Copied (enable Accessibility to auto-paste)",
                    autoDismissAfter: 4.0
                )
            }
        } catch {
            await speechEngine.cancel()
            finishStoppingSession(
                sessionID: sessionID,
                nextPhase: .error(error.localizedDescription),
                nextStatus: "Error",
                autoDismissAfter: 3.0
            )
        }
    }

    private func finishStoppingSession(
        sessionID: UUID,
        nextPhase: OverlayPhase,
        nextStatus: String,
        autoDismissAfter: Double?
    ) {
        guard case .stopping(sessionID) = sessionState else { return }
        sessionState = .idle
        activeSessionTask = nil
        stopRequestedDuringStart = false
        cancelRequestedDuringStart = false
        isRecording = false
        isHandsFreeLocked = false
        panelController.model.isHandsFree = false
        statusSummary = nextStatus
        panelController.model.phase = nextPhase
        if let autoDismissAfter {
            scheduleAutoDismiss(after: autoDismissAfter)
        }

        if pendingRestartAfterStop {
            pendingRestartAfterStop = false
            beginDictation()
        }
    }

    private func isActiveStart(_ sessionID: UUID) -> Bool {
        guard case .starting(sessionID) = sessionState else { return false }
        return !Task.isCancelled && !stopRequestedDuringStart && !cancelRequestedDuringStart
    }

    private func isOwningSession(_ sessionID: UUID) -> Bool {
        switch sessionState {
        case .starting(sessionID), .listening(sessionID):
            return true
        default:
            return false
        }
    }

    /// Awaits any in-flight start/stop task (intended for deterministic unit tests).
    public func waitForIdle() async {
        while let task = activeSessionTask {
            await task.value
        }
    }

    public func openFirstMissingPermissionPane() {
        permissionProvider.refresh()
        if !permissionProvider.snapshot.microphoneGranted {
            permissionProvider.openSystemSettings(.microphone)
        } else if !permissionProvider.snapshot.speechGranted {
            permissionProvider.openSystemSettings(.speechRecognition)
        } else if !permissionProvider.snapshot.accessibilityGranted {
            permissionProvider.openSystemSettings(.accessibility)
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
        activeSessionTask?.cancel()
        if let terminateObserver {
            NotificationCenter.default.removeObserver(terminateObserver)
        }
    }
}
