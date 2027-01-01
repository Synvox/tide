import AppKit
import Combine
import CoreAudio
import Foundation
import SwiftUI
import OSLog

public enum DictationSessionState: Equatable, Sendable {
    case idle
    case starting(UUID)
    case listening(UUID)
    case stopping(UUID)
}

@MainActor
public final class AppCoordinator: ObservableObject {
    public static let autoPasteDefaultsKey = "Tide.autoPasteEnabled"
    public static let smartCorrectionsDefaultsKey = "Tide.smartCorrectionsEnabled"
    private let defaults: UserDefaults

    /// When false (default) finished text is copied to the clipboard and the notch says
    /// "Copied — press ⌘V to paste". When true Tide synthesizes ⌘V, which needs Accessibility.
    @Published public var autoPasteEnabled: Bool {
        didSet {
            defaults.set(autoPasteEnabled, forKey: Self.autoPasteDefaultsKey)
            permissionsSetupModel.updateConfiguration(hotkey: selectedHotkey, autoPasteEnabled: autoPasteEnabled)
            refreshOverlayDeliveryMode()
            if autoPasteEnabled && !permissionProvider.snapshot.accessibilityGranted {
                permissionProvider.promptAccessibility()
            }
        }
    }

    @Published public var selectedHotkey: HotkeyOption {
        didSet {
            HotkeyPreferences.save(selectedHotkey)
            hotkeyMonitor.updateHotkey(selectedHotkey)
            panelController.model.hotkeyBadge = selectedHotkey.shortBadge
            synchronizeHotkeyHealth()
            permissionsSetupModel.updateConfiguration(hotkey: selectedHotkey, autoPasteEnabled: autoPasteEnabled)
            presentSetupIfHotkeyUnavailable()
        }
    }

    /// Use Apple's on-device language model to apply spoken self-corrections at the end of dictation.
    @Published public var smartCorrectionsEnabled: Bool {
        didSet {
            defaults.set(smartCorrectionsEnabled, forKey: Self.smartCorrectionsDefaultsKey)
        }
    }
    @Published public private(set) var smartCorrectionAvailability: SmartCorrectionAvailability = .unavailable("checking…")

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
    private let smartCorrectionPipeline: SmartCorrectionPipeline
    private var commandCueTask: Task<Void, Never>?
    private var lastCommandCount = 0

    private var activeSessionTask: Task<Void, Never>?
    private var stopRequestedDuringStart: Bool = false
    private var cancelRequestedDuringStart: Bool = false
    private var pendingRestartAfterStop: Bool = false
    private var dismissTask: Task<Void, Never>?
    private var demoTimer: Timer?
    private var demoTranscriptTask: Task<Void, Never>?
    private var demoSequenceTask: Task<Void, Never>?
    private var demoTick: Double = 0
    private var terminateObserver: NSObjectProtocol?
    private var menuTrackingObserver: NSObjectProtocol?
    private var helpWindowController: TideHelpWindowController?
    private var setupChanges: AnyCancellable?
    private var audioListener: MicrophoneDeviceMonitor?
    @Published private var microphoneDeviceMissing = false
    @Published private var microphoneFailure = false
    @Published public private(set) var hotkeyMonitorUnavailable = false
    private var automaticallyPresentsSetup = false

    public var engineDisplayName: String {
        speechEngine.displayName
    }

    public init(
        speechEngine: (any SpeechEngine)? = nil,
        permissionProvider: (any PermissionProviding)? = nil,
        textInserter: (any TextInserting)? = nil,
        panelController: NotchPanelController? = nil,
        startHotkeyMonitor: Bool = true,
        autoPresentPermissionsOnLaunch: Bool? = nil,
        defaults: UserDefaults = .standard,
        transcriptCorrector: (any TranscriptCorrecting)? = nil,
        smartCorrectionTimeout: TimeInterval = 1.5
    ) {
        let savedHotkey = HotkeyPreferences.load()
        self.defaults = defaults
        self.selectedHotkey = savedHotkey
        self.autoPasteEnabled = defaults.bool(forKey: Self.autoPasteDefaultsKey)
        if defaults.object(forKey: Self.smartCorrectionsDefaultsKey) == nil {
            self.smartCorrectionsEnabled = true
        } else {
            self.smartCorrectionsEnabled = defaults.bool(forKey: Self.smartCorrectionsDefaultsKey)
        }
        self.smartCorrectionPipeline = SmartCorrectionPipeline(
            corrector: transcriptCorrector ?? FoundationModelCorrector(),
            timeout: smartCorrectionTimeout
        )
        let defaultPermissions = PermissionsManager()
        let resolvedPermissions = permissionProvider ?? defaultPermissions
        self.permissions = defaultPermissions
        self.permissionProvider = resolvedPermissions
        let setupModel = PermissionsSetupModel(
            permissionProvider: resolvedPermissions,
            hotkey: savedHotkey,
            autoPasteEnabled: defaults.bool(forKey: Self.autoPasteDefaultsKey)
        )
        self.permissionsSetupModel = setupModel
        let isRunningTests = NSClassFromString("XCTestCase") != nil
        self.permissionsWindowController = isRunningTests ? nil : PermissionsSetupWindowController(model: setupModel)
        self.panelController = panelController ?? NotchPanelController()
        self.speechEngine = speechEngine ?? SpeechEngineFactory.makeDefaultEngine()
        self.textInserter = textInserter ?? TextInserter()
        self.hotkeyMonitor = GlobalHotkeyMonitor(hotkey: savedHotkey)

        self.panelController.model.hotkeyBadge = savedHotkey.shortBadge
        self.panelController.model.autoPasteActive = PasteModeSelector.mode(
            autoPasteEnabled: defaults.bool(forKey: Self.autoPasteDefaultsKey),
            accessibilityGranted: resolvedPermissions.snapshot.accessibilityGranted
        ) == .autoPaste
        self.speechEngine.spectrumRelay?.connect(self.panelController.model.levelMailbox)
        refreshSmartCorrectionAvailability()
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
        setupModel.checkHotkeyMonitor = { [weak self] in
            guard let self else { return false }
            let healthy = self.hotkeyMonitor.checkHealth()
            self.synchronizeHotkeyHealth()
            return !healthy
        }
        hotkeyMonitor.onAvailabilityChanged = { [weak self] _ in
            guard let self else { return }
            // Synchronize after start/stop finishes switching hotkeys.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.synchronizeHotkeyHealth()
                self.presentSetupIfHotkeyUnavailable()
            }
        }
        automaticallyPresentsSetup = (autoPresentPermissionsOnLaunch ?? !isRunningTests)
            && !ProcessInfo.processInfo.arguments.contains("--demo-overlay")
        if startHotkeyMonitor {
            hotkeyMonitor.start()
            synchronizeHotkeyHealth()
            let permission = resolvedPermissions.snapshot
            Logger(subsystem: "com.ryanallred.tide", category: "permissions").notice(
                "Permissions: microphone \(String(describing: permission.microphoneStatus), privacy: .public), speech \(String(describing: permission.speechStatus), privacy: .public), input monitoring \(String(describing: permission.inputMonitoringStatus), privacy: .public), accessibility \(permission.accessibilityGranted, privacy: .public)"
            )
        }

        if !isRunningTests {
            menuTrackingObserver = NotificationCenter.default.addObserver(
                forName: NSMenu.didBeginTrackingNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshMenuStatus()
                }
            }
            refreshMicrophoneAvailability()
            audioListener = MicrophoneDeviceMonitor { [weak self] in
                self?.refreshMicrophoneAvailability()
            }
        }
        setupChanges = setupModel.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async {
                self?.objectWillChange.send()
            }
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
            configureDemoFromArguments()
        } else if shouldAutoPresent {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.evaluateLaunchPermissionsSetup()
            }
        }
    }

    @discardableResult
    public func evaluateLaunchPermissionsSetup() -> Bool {
        let presented = permissionsSetupModel.evaluateLaunchPresentation()
        if permissionsSetupModel.hotkeyMonitorUnavailable {
            presentedHotkeyFailure = true
        }
        return presented
    }

    public func openPermissionsSetup() {
        permissionsSetupModel.present()
    }

    func openHelp() {
        if helpWindowController == nil {
            helpWindowController = TideHelpWindowController(coordinator: self)
        }
        helpWindowController?.show()
    }

    var menuProblem: String? {
        TideMenuProblem.title(
            permissions: permissionsSetupModel.snapshot,
            hotkey: selectedHotkey,
            autoPasteEnabled: autoPasteEnabled,
            hotkeyUnavailable: hotkeyMonitorUnavailable,
            microphoneMissing: microphoneDeviceMissing || microphoneFailure,
            hasError: statusSummary == "Error"
        )
    }

    func refreshMenuStatus() {
        refreshPermissionStatus()
        refreshSmartCorrectionAvailability()
        refreshMicrophoneAvailability()
    }

    private func refreshMicrophoneAvailability() {
        guard NSClassFromString("XCTestCase") == nil else { return }
        let available: Bool
        if let device = AudioInputValidator.defaultInputDevice() {
            available = AudioInputValidator.hasInputStreams(device)
        } else {
            available = false
        }
        if microphoneDeviceMissing != !available {
            microphoneDeviceMissing = !available
        }
    }

    private func recordDictationError(_ error: Error) {
        if case SpeechEngineError.microphoneUnavailable = error {
            microphoneFailure = true
        }
    }

    private var presentedHotkeyFailure = false

    private func synchronizeHotkeyHealth() {
        let unavailable = hotkeyMonitor.isUnavailable
        if hotkeyMonitorUnavailable != unavailable {
            hotkeyMonitorUnavailable = unavailable
        }
        permissionsSetupModel.setHotkeyMonitorUnavailable(unavailable)
        if !unavailable {
            presentedHotkeyFailure = false
        }
    }

    private func presentSetupIfHotkeyUnavailable() {
        guard automaticallyPresentsSetup,
              permissionsSetupModel.hasEvaluatedLaunchPresentation,
              hotkeyMonitorUnavailable,
              !presentedHotkeyFailure else { return }
        presentedHotkeyFailure = true
        if !permissionsSetupModel.isVisible {
            permissionsSetupModel.present()
        }
    }

    public func refreshPermissionStatus() {
        permissionsSetupModel.refreshStatus()
        permissions.refresh()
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
        demoTimer = nil
        // Animated synthetic waveform driven at display rate. Never touches the microphone.
        panelController.model.startLevelDisplay { t in
            NotchOverlayModel.demoLevel(at: t + 28.0 / 60.0)
        }
    }

    public func stopDemoPreview() {
        demoTranscriptTask?.cancel()
        demoTranscriptTask = nil
        demoTimer?.invalidate()
        demoTimer = nil
        demoSequenceTask?.cancel()
        demoSequenceTask = nil
        isDemoPreviewActive = false
        statusSummary = "Ready"
        panelController.model.isHandsFree = false
        panelController.model.phase = .hidden
        panelController.model.stopLevelDisplay()
        panelController.model.resetWaveform()
    }

    private func refreshOverlayDeliveryMode() {
        panelController.model.autoPasteActive = PasteModeSelector.mode(
            autoPasteEnabled: autoPasteEnabled,
            accessibilityGranted: permissionProvider.snapshot.accessibilityGranted
        ) == .autoPaste
    }

    /// Preview-only launch options for inspecting animation frames without using the microphone.
    /// --demo-state listening|empty|handsfree|starting|transcribing|polishing|copied|scratched|permissions
    /// --demo-delay seconds before opening; --demo-collapse seconds until closing.
    private func configureDemoFromArguments() {
        let args = ProcessInfo.processInfo.arguments
        func value(_ name: String) -> String? {
            guard let i = args.firstIndex(of: name), args.indices.contains(i + 1) else { return nil }
            return args[i + 1]
        }
        let state = value("--demo-state") ?? "listening"
        let delay = max(0, Double(value("--demo-delay") ?? "") ?? 0)
        let collapse = Double(value("--demo-collapse") ?? "")

        let show: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            self.refreshOverlayDeliveryMode()
            if delay > 0 {
                self.repositionDemoPanel()
            }
            self.startDemoPreview()
            let overlay = self.panelController.model
            switch state {
            case "listening":
                // Briefly show the placeholder before the simulated speech arrives.
                let finalized = overlay.finalizedTranscript
                let volatile = overlay.volatileTranscript
                overlay.finalizedTranscript = ""
                overlay.volatileTranscript = ""
                self.demoTranscriptTask?.cancel()
                self.demoTranscriptTask = Task { @MainActor [weak self] in
                    do {
                        try await Task.sleep(nanoseconds: 2_400_000_000)
                    } catch { return }
                    guard !Task.isCancelled, let self, self.isDemoPreviewActive else { return }
                    self.panelController.model.finalizedTranscript = finalized
                    self.panelController.model.volatileTranscript = volatile
                    self.demoTranscriptTask = nil
                }
            case "empty":
                overlay.finalizedTranscript = ""
                overlay.volatileTranscript = ""
            case "handsfree":
                overlay.isHandsFree = true
                overlay.finalizedTranscript = ""
                overlay.volatileTranscript = ""
            case "starting":
                overlay.finalizedTranscript = ""
                overlay.volatileTranscript = ""
                overlay.phase = .starting
            case "transcribing":
                overlay.phase = .finalizing
            case "polishing":
                overlay.phase = .polishing
            case "copied":
                overlay.phase = .copied(overlay.finalizedTranscript)
            case "scratched":
                overlay.commandCue = "Scratched"
                overlay.commandRemovedText = "This was a mistake."
            case "permissions":
                overlay.phase = .permissionRequired(["Microphone"])
            default:
                break
            }
        }

        if delay == 0 {
            show()
        }
        guard delay > 0 || collapse != nil else { return }
        demoSequenceTask = Task { @MainActor [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled else { return }
                show()
            }
            if let collapse, collapse >= 0 {
                try? await Task.sleep(nanoseconds: UInt64(collapse * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                // Clear the stored task before stopping so the current task stays valid.
                self.demoSequenceTask = nil
                self.stopDemoPreview()
            }
        }
    }

    private func repositionDemoPanel() {
        panelController.repositionOnPreferredScreen()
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
        if microphoneFailure {
            microphoneFailure = false
        }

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
        refreshOverlayDeliveryMode()
        panelController.model.beginStartingSession()
        panelController.model.startLevelDisplay()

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
            panelController.model.stopLevelDisplay()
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
                        if update.commandCount > self.lastCommandCount, let command = update.lastCommand {
                            self.lastCommandCount = update.commandCount
                            self.showCommandCue(command, removed: update.lastRemovedText)
                        } else {
                            self.lastCommandCount = update.commandCount
                        }
                    }
                },
                onAudioLevel: { [weak mailbox = panelController.model.levelMailbox] level in
                    // Audio thread: just store the level. The main thread drains it once per frame.
                    mailbox?.submit(Float(level))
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
                panelController.model.stopLevelDisplay()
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
                recordDictationError(error)
                panelController.model.phase = .error(error.localizedDescription)
                panelController.model.stopLevelDisplay()
                scheduleAutoDismiss(after: 3.5)
            }
        }
    }

    private func runStopAndPaste(sessionID: UUID) async {
        do {
            let text = try await speechEngine.stop()
            // The microphone is fully released once stop() returns. Everything below is text-only.
            var trimmed = VoiceCommandParser.process(text).text
            if smartCorrectionsEnabled, smartCorrectionAvailability.isAvailable,
               SmartCorrectionPipeline.needsSmartCorrection(trimmed) {
                statusSummary = "Polishing…"
                panelController.model.finalizedTranscript = trimmed
                panelController.model.volatileTranscript = ""
                panelController.model.phase = .polishing
                let outcome = await smartCorrectionPipeline.run(trimmed, enabled: true)
                if case .corrected(let corrected) = outcome {
                    // Re-run deterministic commands in case the model spelled one out.
                    trimmed = VoiceCommandParser.process(corrected).text
                }
                guard case .stopping(sessionID) = sessionState else { return }
            }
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
            permissionProvider.refresh()
            let mode = PasteModeSelector.mode(
                autoPasteEnabled: autoPasteEnabled,
                accessibilityGranted: permissionProvider.snapshot.accessibilityGranted
            )
            switch mode {
            case .autoPaste:
                if textInserter.insertAtCursor(trimmed) {
                    finishStoppingSession(
                        sessionID: sessionID,
                        nextPhase: .inserted(trimmed),
                        nextStatus: "Ready",
                        autoDismissAfter: 1.0
                    )
                    return
                }
                fallthrough
            case .copy:
                textInserter.copyToPasteboard(trimmed)
                finishStoppingSession(
                    sessionID: sessionID,
                    nextPhase: .copied(trimmed),
                    nextStatus: "Copied — press ⌘V to paste",
                    autoDismissAfter: 1.8
                )
            }
        } catch {
            await speechEngine.cancel()
            if case .stopping(sessionID) = sessionState {
                recordDictationError(error)
            }
            finishStoppingSession(
                sessionID: sessionID,
                nextPhase: .error(error.localizedDescription),
                nextStatus: "Error",
                autoDismissAfter: 3.0
            )
        }
    }

    public func refreshSmartCorrectionAvailability() {
        smartCorrectionAvailability = smartCorrectionPipeline.corrector.availability()
    }

    private func showCommandCue(_ command: VoiceCommand, removed: String) {
        commandCueTask?.cancel()
        panelController.model.commandCue = command.cueLabel
        panelController.model.commandRemovedText = command.removesText ? removed : ""
        commandCueTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            guard !Task.isCancelled, let self else { return }
            self.panelController.model.commandCue = nil
            self.panelController.model.commandRemovedText = ""
        }
    }

    private func clearCommandCue() {
        commandCueTask?.cancel()
        commandCueTask = nil
        panelController.model.commandCue = nil
        panelController.model.commandRemovedText = ""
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
        panelController.model.stopLevelDisplay()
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
        demoTranscriptTask?.cancel()
        demoTimer?.invalidate()
        dismissTask?.cancel()
        activeSessionTask?.cancel()
        if let terminateObserver {
            NotificationCenter.default.removeObserver(terminateObserver)
        }
        if let menuTrackingObserver {
            NotificationCenter.default.removeObserver(menuTrackingObserver)
        }
    }
}
