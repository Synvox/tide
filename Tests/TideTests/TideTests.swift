import AVFoundation
import Carbon.HIToolbox
import CoreGraphics
import XCTest
@testable import Tide

// MARK: - Test Doubles

private final class FakeSpeechEngine: SpeechEngine, @unchecked Sendable {
    let displayName = "Fake Speech Engine"
    let isOnDevice = true

    private let lock = NSLock()
    var startDelayNanoseconds: UInt64 = 0
    var stopDelayNanoseconds: UInt64 = 0
    var transcriptToReturn: String = "Hello from fake engine"
    var errorToThrowOnStart: Error?

    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var cancelCount = 0
    private(set) var isCapturing = false

    func start(
        onTranscript: @escaping @Sendable (TranscriptUpdate) -> Void,
        onAudioLevel: @escaping @Sendable (CGFloat) -> Void,
        onStatus: @escaping @Sendable (SpeechEngineStatus) -> Void
    ) async throws {
        lock.lock()
        if isCapturing {
            lock.unlock()
            throw SpeechEngineError.alreadyRunning
        }
        startCount += 1
        let delay = startDelayNanoseconds
        let startError = errorToThrowOnStart
        lock.unlock()

        onStatus(.starting)

        if delay > 0 {
            try await Task.sleep(nanoseconds: delay)
        }
        try Task.checkCancellation()

        if let startError {
            throw startError
        }

        lock.lock()
        isCapturing = true
        lock.unlock()

        onStatus(.listening)
        onAudioLevel(0.5)
        onTranscript(TranscriptUpdate(finalized: "", volatile: transcriptToReturn, combined: transcriptToReturn))
    }

    func stop() async throws -> String {
        lock.lock()
        stopCount += 1
        isCapturing = false
        let delay = stopDelayNanoseconds
        let text = transcriptToReturn
        lock.unlock()

        if delay > 0 {
            try? await Task.sleep(nanoseconds: delay)
        }
        return text
    }

    func cancel() async {
        lock.lock()
        cancelCount += 1
        isCapturing = false
        lock.unlock()
    }
}

@MainActor
private final class FakePermissions: PermissionProviding {
    var snapshot: PermissionSnapshot
    var micDelayNanoseconds: UInt64 = 0
    var nextMicrophoneStatusAfterRequest: PermissionStatus?
    var nextSpeechStatusAfterRequest: PermissionStatus?

    private(set) var refreshCount = 0
    private(set) var micRequestCount = 0
    private(set) var speechRequestCount = 0
    private(set) var accessibilityPromptCount = 0
    private(set) var openedPanes: [PermissionPane] = []

    init(
        micStatus: PermissionStatus,
        speechStatus: PermissionStatus,
        accessibility: Bool = true
    ) {
        self.snapshot = PermissionSnapshot(
            microphoneStatus: micStatus,
            speechStatus: speechStatus,
            accessibilityGranted: accessibility
        )
    }

    init(mic: Bool = true, speech: Bool = true, accessibility: Bool = true) {
        self.snapshot = PermissionSnapshot(
            microphoneGranted: mic,
            speechGranted: speech,
            accessibilityGranted: accessibility
        )
    }

    func refresh() {
        refreshCount += 1
    }

    func requestMicrophoneIfNeeded() async -> Bool {
        micRequestCount += 1
        if micDelayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: micDelayNanoseconds)
        }
        if let next = nextMicrophoneStatusAfterRequest {
            snapshot = PermissionSnapshot(
                microphoneStatus: next,
                speechStatus: snapshot.speechStatus,
                accessibilityGranted: snapshot.accessibilityGranted
            )
        }
        return snapshot.microphoneGranted
    }

    func requestSpeechRecognitionIfNeeded() async -> Bool {
        speechRequestCount += 1
        if let next = nextSpeechStatusAfterRequest {
            snapshot = PermissionSnapshot(
                microphoneStatus: snapshot.microphoneStatus,
                speechStatus: next,
                accessibilityGranted: snapshot.accessibilityGranted
            )
        }
        return snapshot.speechGranted
    }

    private(set) var inputMonitoringRequestCount = 0

    func promptAccessibility() {
        accessibilityPromptCount += 1
    }

    func requestInputMonitoring() {
        inputMonitoringRequestCount += 1
    }

    func openSystemSettings(_ pane: PermissionPane) {
        openedPanes.append(pane)
    }
}

@MainActor
private final class FakeTextInserter: TextInserting {
    private(set) var insertedTexts: [String] = []
    var shouldSucceed = true

    private(set) var copiedTexts: [String] = []

    @discardableResult
    func insertAtCursor(_ text: String) -> Bool {
        insertedTexts.append(text)
        return shouldSucceed
    }

    func copyToPasteboard(_ text: String) {
        copiedTexts.append(text)
    }
}

/// Isolated defaults so tests never read or write the user's real Tide preferences.
@MainActor
private func makeTestDefaults() -> UserDefaults {
    let name = "TideTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

// MARK: - Tests

final class TideTests: XCTestCase {

    // MARK: Push-to-Talk & Hands-Free State Machine

    func testHoldAndReleasePastes() {
        var sm = PushToTalkStateMachine(hotkey: .rightOption, shortTapThreshold: 0.25, doubleTapWindow: 0.35)

        // Left Option ignored when Right Option is selected
        XCTAssertEqual(
            sm.handleFlagsChanged(keyCode: UInt16(kVK_Option), flags: .maskAlternate, now: 1.0),
            .ignore
        )
        XCTAssertFalse(sm.isActive)

        // Right Option down -> start
        XCTAssertEqual(
            sm.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), flags: .maskAlternate, now: 1.0),
            .startRecording
        )
        XCTAssertTrue(sm.isPressed)
        XCTAssertTrue(sm.isActive)

        // Repeat while held -> ignore
        XCTAssertEqual(
            sm.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), flags: .maskAlternate, now: 1.4),
            .ignore
        )

        // Release after hold (>= 0.25s) -> stopAndPaste
        XCTAssertEqual(
            sm.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), flags: [], now: 1.8),
            .stopAndPaste
        )
        XCTAssertFalse(sm.isActive)
        XCTAssertEqual(sm.state, .idle)
    }

    func testDoubleTapLocksHandsFreeAndNextPressPastesAndCloses() {
        var sm = PushToTalkStateMachine(hotkey: .rightOption, shortTapThreshold: 0.25, doubleTapWindow: 0.35)

        // 1st tap down
        XCTAssertEqual(
            sm.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), flags: .maskAlternate, now: 10.00),
            .startRecording
        )
        // 1st tap up quickly (0.08s < 0.25s) -> await second tap
        XCTAssertEqual(
            sm.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), flags: [], now: 10.08),
            .awaitSecondTap
        )
        XCTAssertTrue(sm.isActive)
        XCTAssertFalse(sm.isHandsFreeLocked)

        // 2nd tap down within 0.35s window -> lock hands-free
        XCTAssertEqual(
            sm.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), flags: .maskAlternate, now: 10.22),
            .lockHandsFree
        )
        XCTAssertTrue(sm.isHandsFreeLocked)

        // Release of 2nd tap -> stays locked
        XCTAssertEqual(
            sm.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), flags: [], now: 10.30),
            .ignore
        )
        XCTAssertTrue(sm.isHandsFreeLocked)

        // Modifier combo while hands-free (e.g. Cmd+RightOption) -> ignored
        XCTAssertEqual(
            sm.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), flags: [.maskAlternate, .maskCommand], now: 12.00),
            .ignore
        )
        XCTAssertTrue(sm.isHandsFreeLocked)

        // Next bare press of Right Option -> stopAndPaste (once!)
        XCTAssertEqual(
            sm.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), flags: .maskAlternate, now: 14.00),
            .stopAndPaste
        )
        XCTAssertFalse(sm.isHandsFreeLocked)

        // Release of that finishing press -> ignored, returns to idle
        XCTAssertEqual(
            sm.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), flags: [], now: 14.12),
            .ignore
        )
        XCTAssertEqual(sm.state, .idle)
    }

    func testSingleShortTapCancelsAfterWindow() {
        var sm = PushToTalkStateMachine(hotkey: .rightOption, shortTapThreshold: 0.25, doubleTapWindow: 0.35)

        XCTAssertEqual(
            sm.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), flags: .maskAlternate, now: 5.00),
            .startRecording
        )
        XCTAssertEqual(
            sm.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), flags: [], now: 5.09),
            .awaitSecondTap
        )

        // Before window elapses -> ignore
        XCTAssertEqual(sm.handleDoubleTapTimeout(now: 5.30), .ignore)
        XCTAssertTrue(sm.isActive)

        // After 0.35s window -> cancelRecording
        XCTAssertEqual(sm.handleDoubleTapTimeout(now: 5.45), .cancelRecording)
        XCTAssertEqual(sm.state, .idle)
        XCTAssertFalse(sm.isActive)
    }

    func testEscapeCancelsHandsFree() {
        var sm = PushToTalkStateMachine(hotkey: .rightOption)
        _ = sm.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), flags: .maskAlternate, now: 1.00)
        _ = sm.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), flags: [], now: 1.05)
        XCTAssertEqual(
            sm.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), flags: .maskAlternate, now: 1.15),
            .lockHandsFree
        )
        _ = sm.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), flags: [], now: 1.20)

        XCTAssertEqual(sm.handleEscape(), .cancelRecording)
        XCTAssertEqual(sm.state, .idle)
        XCTAssertEqual(sm.handleEscape(), .ignore)
    }

    func testPushToTalkIgnoresCommandCombo() {
        var sm = PushToTalkStateMachine(hotkey: .rightOption)
        XCTAssertEqual(
            sm.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), flags: [.maskAlternate, .maskCommand], now: 1.0),
            .ignore
        )
        XCTAssertEqual(sm.state, .idle)
    }

    // MARK: AppCoordinator Microphone Lifecycle

    @MainActor
    func testIdleAtLaunchDoesNotStartCapture() async {
        let engine = FakeSpeechEngine()
        let perms = FakePermissions()
        let inserter = FakeTextInserter()
        let coordinator = AppCoordinator(
            speechEngine: engine,
            permissionProvider: perms,
            textInserter: inserter,
            startHotkeyMonitor: false,
            defaults: {
                let d = makeTestDefaults()
                d.set(true, forKey: AppCoordinator.autoPasteDefaultsKey)
                return d
            }()
        )

        XCTAssertEqual(engine.startCount, 0)
        XCTAssertFalse(engine.isCapturing)
        XCTAssertFalse(coordinator.isRecording)
        XCTAssertEqual(coordinator.panelController.model.phase, .hidden)

        // Demo preview must also never touch the microphone
        coordinator.startDemoPreview()
        XCTAssertEqual(engine.startCount, 0)
        XCTAssertFalse(engine.isCapturing)
        coordinator.stopDemoPreview()
    }

    @MainActor
    func testCaptureStartsOnlyOnPressAndStopsOnRelease() async {
        let engine = FakeSpeechEngine()
        engine.transcriptToReturn = "dictated text"
        let perms = FakePermissions()
        let inserter = FakeTextInserter()
        let coordinator = AppCoordinator(
            speechEngine: engine,
            permissionProvider: perms,
            textInserter: inserter,
            startHotkeyMonitor: false,
            defaults: {
                let d = makeTestDefaults()
                d.set(true, forKey: AppCoordinator.autoPasteDefaultsKey)
                return d
            }()
        )

        coordinator.beginDictation()
        await coordinator.waitForIdle()

        XCTAssertEqual(engine.startCount, 1)
        XCTAssertTrue(engine.isCapturing)
        XCTAssertTrue(coordinator.isRecording)
        XCTAssertEqual(coordinator.panelController.model.phase, .listening)

        coordinator.endDictation()
        await coordinator.waitForIdle()

        XCTAssertEqual(engine.stopCount, 1)
        XCTAssertFalse(engine.isCapturing)
        XCTAssertFalse(coordinator.isRecording)
        XCTAssertEqual(inserter.insertedTexts, ["dictated text"])
    }

    @MainActor
    func testReleaseDuringSlowStartupCancelsCleanlyWithoutLeakingMic() async {
        let engine = FakeSpeechEngine()
        engine.startDelayNanoseconds = 200_000_000 // 200ms startup
        let perms = FakePermissions()
        let inserter = FakeTextInserter()
        let coordinator = AppCoordinator(
            speechEngine: engine,
            permissionProvider: perms,
            textInserter: inserter,
            startHotkeyMonitor: false,
            defaults: {
                let d = makeTestDefaults()
                d.set(true, forKey: AppCoordinator.autoPasteDefaultsKey)
                return d
            }()
        )

        coordinator.beginDictation()
        XCTAssertEqual(coordinator.panelController.model.phase, .starting)
        // Release immediately before startup finishes
        try? await Task.sleep(nanoseconds: 25_000_000)
        coordinator.endDictation()
        await coordinator.waitForIdle()

        XCTAssertFalse(engine.isCapturing)
        XCTAssertFalse(coordinator.isRecording)
        XCTAssertEqual(coordinator.sessionState, .idle)
        XCTAssertEqual(coordinator.panelController.model.phase, .hidden)

        // Subsequent press must succeed without throwing alreadyRunning
        engine.startDelayNanoseconds = 0
        coordinator.beginDictation()
        await coordinator.waitForIdle()
        XCTAssertTrue(engine.isCapturing)
        XCTAssertEqual(coordinator.panelController.model.phase, .listening)

        coordinator.cancelDictation()
        await coordinator.waitForIdle()
        XCTAssertFalse(engine.isCapturing)
        XCTAssertTrue(inserter.insertedTexts.isEmpty)
    }

    @MainActor
    func testPermissionDeniedNeverStartsCapture() async {
        let engine = FakeSpeechEngine()
        let perms = FakePermissions(mic: false, speech: true)
        let inserter = FakeTextInserter()
        let coordinator = AppCoordinator(
            speechEngine: engine,
            permissionProvider: perms,
            textInserter: inserter,
            startHotkeyMonitor: false,
            defaults: {
                let d = makeTestDefaults()
                d.set(true, forKey: AppCoordinator.autoPasteDefaultsKey)
                return d
            }()
        )

        coordinator.beginDictation()
        await coordinator.waitForIdle()

        XCTAssertEqual(engine.startCount, 0)
        XCTAssertFalse(engine.isCapturing)
        XCTAssertFalse(coordinator.isRecording)
        XCTAssertEqual(coordinator.panelController.model.phase, .permissionRequired(["Microphone"]))
    }

    @MainActor
    func testPressWhileFinalizingQueuesCleanRestart() async {
        let engine = FakeSpeechEngine()
        engine.stopDelayNanoseconds = 100_000_000 // 100ms finalize
        let perms = FakePermissions()
        let inserter = FakeTextInserter()
        let coordinator = AppCoordinator(
            speechEngine: engine,
            permissionProvider: perms,
            textInserter: inserter,
            startHotkeyMonitor: false,
            defaults: {
                let d = makeTestDefaults()
                d.set(true, forKey: AppCoordinator.autoPasteDefaultsKey)
                return d
            }()
        )

        coordinator.beginDictation()
        await coordinator.waitForIdle()
        XCTAssertTrue(engine.isCapturing)

        coordinator.endDictation()
        // Press again while stop() is still finalizing
        coordinator.beginDictation()
        await coordinator.waitForIdle()

        // Should have cleanly restarted without hitting SpeechEngineError.alreadyRunning
        XCTAssertEqual(engine.startCount, 2)
        XCTAssertTrue(engine.isCapturing)
        XCTAssertEqual(coordinator.panelController.model.phase, .listening)

        coordinator.cancelDictation()
        await coordinator.waitForIdle()
        XCTAssertFalse(engine.isCapturing)
    }

    // MARK: Existing Core Unit Tests

    func testNotchGeometryUsesPhysicalNotchWhenPresent() {
        let frame = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let metrics = NotchGeometry.metrics(
            screenFrame: frame,
            safeAreaTop: 38,
            auxiliaryTopLeftWidth: 760,
            auxiliaryTopRightWidth: 760
        )
        XCTAssertTrue(metrics.hasPhysicalNotch)
        XCTAssertEqual(metrics.notchWidth, 208)
        XCTAssertEqual(metrics.notchHeight, 38)

        let panelFrame = metrics.panelFrame(expandedWidth: 456, expandedHeight: 152)
        XCTAssertEqual(panelFrame.midX, frame.midX, accuracy: 1.0)
        XCTAssertEqual(panelFrame.maxY, frame.maxY, accuracy: 1.0)
    }

    func testNotchGeometryFallsBackToVirtualNotchOnExternalDisplay() {
        let frame = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let metrics = NotchGeometry.metrics(
            screenFrame: frame,
            safeAreaTop: 0,
            auxiliaryTopLeftWidth: nil,
            auxiliaryTopRightWidth: nil
        )
        XCTAssertFalse(metrics.hasPhysicalNotch)
        XCTAssertEqual(metrics.notchWidth, NotchGeometry.defaultVirtualNotchWidth)
        XCTAssertEqual(metrics.notchHeight, NotchGeometry.defaultVirtualNotchHeight)
    }

    func testContentStartsBelowPhysicalNotchInEveryExpandedState() {
        let long = String(repeating: "this is a long dictation that keeps going ", count: 40)
        let phases: [OverlayPhase] = [
            .starting, .downloadingModel, .listening, .finalizing, .polishing,
            .inserted("Hello"), .copied("Hello"), .permissionRequired(["Microphone"]), .error("Failed")
        ]
        let frame = CGRect(x: 0, y: 0, width: 1512, height: 982)

        for inset: CGFloat in [32, 38] {
            let physical = NotchGeometry.metrics(
                screenFrame: frame,
                safeAreaTop: inset,
                auxiliaryTopLeftWidth: 654,
                auxiliaryTopRightWidth: 654
            )
            XCTAssertTrue(physical.hasPhysicalNotch)
            let top = NotchOverlayLayout.pillTopPadding(metrics: physical)
            XCTAssertGreaterThanOrEqual(top, inset)
            XCTAssertEqual(top, inset, accuracy: 0.001)

            for phase in phases {
                for text in ["", "Hello there", long] {
                    let height = NotchOverlayLayout.pillHeight(
                        phase: phase, finalized: text, volatile: "", metrics: physical
                    )
                    let baseline = NotchOverlayLayout.pillHeight(
                        phase: phase, finalized: text, volatile: "", notchHeight: inset
                    )
                    // Everything below the top padding keeps its original amount of room.
                    let baselineTop = NotchOverlayLayout.pillTopPadding(notchHeight: inset)
                    XCTAssertEqual(height - top, baseline - baselineTop, accuracy: 0.001)
                    XCTAssertEqual(height, baseline, accuracy: 0.001)

                    // The black panel remains attached to the top edge and fits all content.
                    let panel = NotchOverlayLayout.panelFrame(metrics: physical, pillHeight: height)
                    XCTAssertEqual(panel.maxY, frame.maxY, accuracy: 0.5)
                    XCTAssertGreaterThanOrEqual(panel.height + 0.5, height)
                }

                if [.listening, .finalizing, .polishing].contains(phase) {
                    let height = NotchOverlayLayout.pillHeight(
                        phase: phase, finalized: long, volatile: "", metrics: physical
                    )
                    let chrome = NotchOverlayLayout.listeningChromeHeight(
                        notchHeight: inset, hasPhysicalNotch: true
                    )
                    XCTAssertEqual(height, chrome + NotchOverlayLayout.maxTranscriptHeight, accuracy: 0.001)
                }
            }

            XCTAssertEqual(
                NotchOverlayLayout.pillHeight(phase: .hidden, finalized: "", volatile: "", metrics: physical),
                inset
            )
        }

        // A positive safe-area inset must clear the notch even without auxiliary area data.
        let fallback = NotchGeometry.metrics(
            screenFrame: frame, safeAreaTop: 37.5, auxiliaryTopLeftWidth: nil, auxiliaryTopRightWidth: nil
        )
        XCTAssertTrue(fallback.hasPhysicalNotch)
        XCTAssertGreaterThanOrEqual(NotchOverlayLayout.pillTopPadding(metrics: fallback), 37.5)
    }

    func testContentPaddingMatchesVirtualNotchWithoutPhysicalNotch() {
        let frame = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let external = NotchGeometry.metrics(
            screenFrame: frame, safeAreaTop: 0, auxiliaryTopLeftWidth: nil, auxiliaryTopRightWidth: nil
        )
        XCTAssertFalse(external.hasPhysicalNotch)
        XCTAssertEqual(
            NotchOverlayLayout.pillTopPadding(metrics: external),
            NotchGeometry.defaultVirtualNotchHeight,
            accuracy: 0.001
        )
        XCTAssertEqual(NotchOverlayLayout.pillTopPadding(notchHeight: 0), 0)

        let fixed: [(OverlayPhase, CGFloat)] = [
            (.hidden, 32), (.starting, 64 + NotchOverlayLayout.transcriptLineHeight + 2), (.downloadingModel, 92),
            (.inserted("Hello"), 90), (.copied("Hello"), 108),
            (.permissionRequired(["Microphone"]), 112), (.error("Failed"), 112)
        ]
        for (phase, expected) in fixed {
            XCTAssertEqual(
                NotchOverlayLayout.pillHeight(phase: phase, finalized: "", volatile: "", metrics: external),
                expected,
                accuracy: 0.001
            )
        }

        let long = String(repeating: "this is a long dictation that keeps going ", count: 40)
        let expectedChrome: CGFloat = 64
        for phase: OverlayPhase in [.listening, .finalizing, .polishing] {
            XCTAssertEqual(
                NotchOverlayLayout.pillHeight(phase: phase, finalized: "", volatile: "", metrics: external),
                expectedChrome + NotchOverlayLayout.transcriptLineHeight + 2,
                accuracy: 0.001
            )
            XCTAssertEqual(
                NotchOverlayLayout.pillHeight(phase: phase, finalized: long, volatile: "", metrics: external),
                expectedChrome + NotchOverlayLayout.maxTranscriptHeight,
                accuracy: 0.001
            )
        }

        let panel = NotchOverlayLayout.panelFrame(metrics: external, pillHeight: 100)
        XCTAssertEqual(panel.maxY, frame.maxY, accuracy: 0.5)
        XCTAssertEqual(panel.height, 100 + NotchOverlayLayout.auroraOverflowHeight, accuracy: 0.5)
    }

    func testTranscriptAssemblerCombinesFinalAndVolatileCleanly() {
        var assembler = TranscriptAssembler()
        assembler.apply(segment: "Hello world", isFinal: false)
        XCTAssertEqual(assembler.combinedText, "Hello world")

        assembler.apply(segment: "Hello world", isFinal: true)
        XCTAssertEqual(assembler.finalizedText, "Hello world")
        XCTAssertEqual(assembler.volatileText, "")

        assembler.apply(segment: "this is live", isFinal: false)
        XCTAssertEqual(assembler.combinedText, "Hello world this is live")

        assembler.apply(segment: "!", isFinal: true)
        XCTAssertEqual(assembler.combinedText, "Hello world!")
    }

    func testAudioLevelSmootherClampsAndScrollsHistory() {
        var smoother = AudioLevelSmoother(barCount: 28)
        let bars = smoother.push(normalizedLevel: 1.5)
        XCTAssertEqual(bars.count, 28)
        XCTAssertTrue(bars.allSatisfy { $0 >= 0 && $0 <= 1.0 })
        // Newest level enters at the right edge.
        XCTAssertGreaterThan(bars[27], bars[0])

        // History scrolls left: after silence the loud sample moves toward the left.
        for _ in 0..<5 { _ = smoother.advance(level: 0) }
        XCTAssertGreaterThan(smoother.bars[22], smoother.bars[27])
    }

    func testAudioLevelSmootherFastAttackSlowRelease() {
        var smoother = AudioLevelSmoother(barCount: 28)
        _ = smoother.advance(level: 1.0)
        let afterAttack = smoother.envelope
        XCTAssertEqual(afterAttack, 0.6, accuracy: 0.001, "attack should cover ~60% of the jump in one frame")

        _ = smoother.advance(level: 0)
        let released = afterAttack - smoother.envelope
        XCTAssertEqual(released / afterAttack, 0.15, accuracy: 0.001, "release should drop ~15% per frame")
        XCTAssertGreaterThan(afterAttack, released)
    }

    func testAudioLevelSmootherSilenceSettlesToLowIdleShimmer() {
        var smoother = AudioLevelSmoother(barCount: 28)
        for _ in 0..<10 { _ = smoother.advance(level: 1) }
        for _ in 0..<90 { _ = smoother.advance(level: 0) }
        XCTAssertLessThan(smoother.envelope, 0.01)
        XCTAssertTrue(smoother.bars.allSatisfy { $0 > 0.0 && $0 <= 0.13 })
    }

    func testDecibelMappingBoundsAndPerceptualCurve() {
        XCTAssertEqual(AudioLevelSmoother.normalizedLevel(decibels: -80), 0)
        XCTAssertEqual(AudioLevelSmoother.normalizedLevel(decibels: -55), 0)
        XCTAssertEqual(AudioLevelSmoother.normalizedLevel(decibels: -10), 1, accuracy: 0.0001)
        XCTAssertEqual(AudioLevelSmoother.normalizedLevel(decibels: 0), 1)
        XCTAssertEqual(AudioLevelSmoother.normalizedLevel(rms: 0), 0)

        // -55 dBFS RMS amplitude is 10^(-55/20)
        let floorAmp = pow(Float(10), Float(-55) / 20)
        XCTAssertEqual(AudioLevelSmoother.normalizedLevel(rms: floorAmp), 0, accuracy: 0.001)
        let ceilingAmp = pow(Float(10), Float(-10) / 20)
        XCTAssertEqual(AudioLevelSmoother.normalizedLevel(rms: ceilingAmp), 1, accuracy: 0.001)

        // Monotonic
        var previous: Float = -1
        for db in stride(from: Float(-60), through: Float(-5), by: 1) {
            let v = AudioLevelSmoother.normalizedLevel(decibels: db)
            XCTAssertGreaterThanOrEqual(v, previous)
            previous = v
        }

        // Perceptual curve lifts the middle of the range above a linear mapping.
        let mid = AudioLevelSmoother.normalizedLevel(decibels: -32.5)
        XCTAssertGreaterThan(mid, 0.5)
        XCTAssertEqual(mid, pow(Float(0.5), Float(0.65)), accuracy: 0.001)

        // Typical speech around -30 dBFS should be clearly visible.
        XCTAssertGreaterThan(AudioLevelSmoother.normalizedLevel(decibels: -30), 0.55)
    }

    func testAudioLevelMailboxKeepsPeakAndDrainsOnce() {
        let mailbox = AudioLevelMailbox()
        mailbox.submit(0.2, at: 100)
        mailbox.submit(0.7, at: 100.01)
        mailbox.submit(0.4, at: 100.02)
        XCTAssertEqual(mailbox.drain(now: 100.03), 0.7, accuracy: 0.0001)
        // Held briefly when no new buffer arrived
        XCTAssertEqual(mailbox.drain(now: 100.05), 0.7, accuracy: 0.0001)
        // Then decays toward silence
        XCTAssertLessThan(mailbox.drain(now: 100.5), 0.7)
        mailbox.submit(3, at: 101)
        XCTAssertEqual(mailbox.drain(now: 101), 1, accuracy: 0.0001)
    }

    func testTranscriptViewportGrowsUpToSixLinesThenCaps() {
        let oneLine = NotchOverlayLayout.transcriptViewportHeight(finalized: "Hello there", volatile: "")
        XCTAssertEqual(oneLine, NotchOverlayLayout.transcriptLineHeight + 2, accuracy: 0.5)

        let threeLines = NotchOverlayLayout.transcriptViewportHeight(
            finalized: String(repeating: "some dictated words ", count: 9),
            volatile: "and more"
        )
        XCTAssertGreaterThan(threeLines, oneLine)
        XCTAssertLessThanOrEqual(threeLines, NotchOverlayLayout.maxTranscriptHeight)

        let long = String(repeating: "this is a long dictation that keeps going ", count: 40)
        XCTAssertEqual(
            NotchOverlayLayout.transcriptViewportHeight(finalized: long, volatile: ""),
            NotchOverlayLayout.maxTranscriptHeight,
            accuracy: 0.5
        )
        XCTAssertTrue(NotchOverlayLayout.transcriptOverflows(finalized: long, volatile: ""))
        XCTAssertFalse(NotchOverlayLayout.transcriptOverflows(finalized: "short", volatile: ""))

        let shortPill = NotchOverlayLayout.pillHeight(phase: .listening, finalized: "short", volatile: "", notchHeight: 32)
        let longPill = NotchOverlayLayout.pillHeight(phase: .listening, finalized: long, volatile: "", notchHeight: 32)
        XCTAssertGreaterThan(longPill, shortPill)

        let metrics = NotchGeometry.metrics(screenFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080), safeAreaTop: 0, auxiliaryTopLeftWidth: nil, auxiliaryTopRightWidth: nil)
        let frame = NotchOverlayLayout.panelFrame(metrics: metrics, pillHeight: longPill)
        XCTAssertEqual(frame.maxY, metrics.screenFrame.maxY, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(frame.height, longPill)
        XCTAssertEqual(frame.midX, metrics.screenFrame.midX, accuracy: 1.0)
    }

    // MARK: Paste Mode & Required Permissions

    func testPasteModeDefaultsToCopyUnlessAutoPasteEnabledAndTrusted() {
        XCTAssertEqual(PasteModeSelector.mode(autoPasteEnabled: false, accessibilityGranted: false), .copy)
        XCTAssertEqual(PasteModeSelector.mode(autoPasteEnabled: false, accessibilityGranted: true), .copy)
        XCTAssertEqual(PasteModeSelector.mode(autoPasteEnabled: true, accessibilityGranted: false), .copy)
        XCTAssertEqual(PasteModeSelector.mode(autoPasteEnabled: true, accessibilityGranted: true), .autoPaste)
    }

    func testRequiredPermissionsDependOnHotkeyAndAutoPaste() {
        for hotkey in HotkeyOption.allCases {
            XCTAssertEqual(
                PermissionSnapshot.requiredPermissions(hotkey: hotkey, autoPasteEnabled: false),
                [.microphone, .speechRecognition],
                "\(hotkey) should not require Accessibility or Keyboard Monitoring by default"
            )
        }
        XCTAssertEqual(
            PermissionSnapshot.requiredPermissions(hotkey: .rightOption, autoPasteEnabled: true),
            [.microphone, .speechRecognition, .accessibility]
        )
        XCTAssertTrue(HotkeyOption.allCases.contains(.optionSpace))
        XCTAssertTrue(HotkeyOption.optionSpace.usesRegisteredHotkey)
        XCTAssertFalse(HotkeyOption.rightOption.usesRegisteredHotkey)
        XCTAssertEqual(HotkeyOption.optionSpace.carbonHotkey?.keyCode, UInt32(kVK_Space))

        let snapshot = PermissionSnapshot(microphoneGranted: true, speechGranted: true, accessibilityGranted: false)
        XCTAssertTrue(snapshot.allRequiredGranted(hotkey: .rightOption, autoPasteEnabled: false))
        XCTAssertFalse(snapshot.allRequiredGranted(hotkey: .rightOption, autoPasteEnabled: true))
        XCTAssertEqual(snapshot.missingRequired(hotkey: .rightOption, autoPasteEnabled: true), [.accessibility])
    }

    func testRegisteredHotkeyEdgesDriveHoldAndDoubleTap() {
        var sm = PushToTalkStateMachine(hotkey: .optionSpace)
        XCTAssertEqual(sm.handleRegisteredHotkey(isPressed: true, now: 1.0), .startRecording)
        XCTAssertEqual(sm.handleRegisteredHotkey(isPressed: false, now: 1.6), .stopAndPaste)

        var sm2 = PushToTalkStateMachine(hotkey: .optionSpace)
        XCTAssertEqual(sm2.handleRegisteredHotkey(isPressed: true, now: 5.00), .startRecording)
        XCTAssertEqual(sm2.handleRegisteredHotkey(isPressed: false, now: 5.08), .awaitSecondTap)
        XCTAssertEqual(sm2.handleRegisteredHotkey(isPressed: true, now: 5.20), .lockHandsFree)
        XCTAssertEqual(sm2.handleRegisteredHotkey(isPressed: false, now: 5.28), .ignore)
        XCTAssertTrue(sm2.isHandsFreeLocked)
        XCTAssertEqual(sm2.handleRegisteredHotkey(isPressed: true, now: 7.00), .stopAndPaste)
        XCTAssertEqual(sm2.handleRegisteredHotkey(isPressed: false, now: 7.10), .ignore)
        XCTAssertEqual(sm2.state, .idle)
    }

    @MainActor
    func testCopyModeIsDefaultAndLeavesTextOnClipboard() async {
        let engine = FakeSpeechEngine()
        engine.transcriptToReturn = "copy me"
        let inserter = FakeTextInserter()
        let coordinator = AppCoordinator(
            speechEngine: engine,
            permissionProvider: FakePermissions(mic: true, speech: true, accessibility: false),
            textInserter: inserter,
            startHotkeyMonitor: false,
            defaults: makeTestDefaults()
        )
        XCTAssertFalse(coordinator.autoPasteEnabled)

        coordinator.beginDictation()
        await coordinator.waitForIdle()
        coordinator.endDictation()
        await coordinator.waitForIdle()

        XCTAssertEqual(inserter.copiedTexts, ["copy me"])
        XCTAssertTrue(inserter.insertedTexts.isEmpty)
        XCTAssertEqual(coordinator.panelController.model.phase, .copied("copy me"))
    }

    @MainActor
    func testAutoPasteFallsBackToCopyWhenAccessibilityMissing() async {
        let engine = FakeSpeechEngine()
        engine.transcriptToReturn = "fallback"
        let inserter = FakeTextInserter()
        let defaults = makeTestDefaults()
        defaults.set(true, forKey: AppCoordinator.autoPasteDefaultsKey)
        let coordinator = AppCoordinator(
            speechEngine: engine,
            permissionProvider: FakePermissions(mic: true, speech: true, accessibility: false),
            textInserter: inserter,
            startHotkeyMonitor: false,
            defaults: defaults
        )
        XCTAssertTrue(coordinator.autoPasteEnabled)

        coordinator.beginDictation()
        await coordinator.waitForIdle()
        coordinator.endDictation()
        await coordinator.waitForIdle()

        XCTAssertTrue(inserter.insertedTexts.isEmpty, "must not synthesize ⌘V without Accessibility")
        XCTAssertEqual(inserter.copiedTexts, ["fallback"])
        XCTAssertEqual(coordinator.panelController.model.phase, .copied("fallback"))
    }

    @MainActor
    func testSetupWindowDoesNotOpenWhenOnlyAccessibilityMissingAndAutoPasteOff() {
        let perms = FakePermissions(micStatus: .granted, speechStatus: .granted, accessibility: false)
        let model = PermissionsSetupModel(permissionProvider: perms, hotkey: .rightOption, autoPasteEnabled: false)
        XCTAssertFalse(model.evaluateLaunchPresentation())
        XCTAssertFalse(model.isVisible)
        XCTAssertEqual(model.requiredPermissions, [.microphone, .speechRecognition])
    }

    @MainActor
    func testSetupWindowOpensWhenAccessibilityMissingAndAutoPasteOn() {
        let perms = FakePermissions(micStatus: .granted, speechStatus: .granted, accessibility: false)
        let model = PermissionsSetupModel(permissionProvider: perms, hotkey: .rightOption, autoPasteEnabled: true)
        XCTAssertTrue(model.evaluateLaunchPresentation())
        XCTAssertEqual(model.requiredPermissions, [.microphone, .speechRecognition, .accessibility])
    }

    // MARK: Permissions Onboarding Window Logic

    @MainActor
    func testSetupWindowOpensOnceOnLaunchWhenAnyPermissionMissing() {
        let perms = FakePermissions(micStatus: .granted, speechStatus: .denied, accessibility: false)
        let model = PermissionsSetupModel(permissionProvider: perms)
        var openCalls = 0
        model.onRequestOpenWindow = { openCalls += 1 }

        XCTAssertTrue(model.evaluateLaunchPresentation())
        XCTAssertTrue(model.isVisible)
        XCTAssertFalse(model.isAllGrantedCelebration)
        XCTAssertEqual(openCalls, 1)

        // User closes window; calling launch evaluation again must not reopen in a loop
        model.handleWindowClosedByUser()
        XCTAssertFalse(model.isVisible)
        XCTAssertFalse(model.evaluateLaunchPresentation())
        XCTAssertFalse(model.isVisible)
        XCTAssertEqual(openCalls, 1)

        // Reopening on demand (e.g. from menu bar) still works
        model.present()
        XCTAssertTrue(model.isVisible)
        XCTAssertEqual(openCalls, 2)
    }

    @MainActor
    func testSetupWindowDoesNotOpenOnLaunchWhenAllPermissionsGranted() {
        let perms = FakePermissions(mic: true, speech: true, accessibility: true)
        let model = PermissionsSetupModel(permissionProvider: perms)
        var openCalls = 0
        model.onRequestOpenWindow = { openCalls += 1 }

        XCTAssertFalse(model.evaluateLaunchPresentation())
        XCTAssertFalse(model.isVisible)
        XCTAssertEqual(openCalls, 0)
    }

    @MainActor
    func testSetupWindowActionButtonsPromptWhenNotDeterminedAndOpenSettingsWhenDenied() async {
        let perms = FakePermissions(micStatus: .notDetermined, speechStatus: .denied, accessibility: false)
        perms.nextMicrophoneStatusAfterRequest = .granted
        let model = PermissionsSetupModel(permissionProvider: perms)
        model.present()

        // Mic is notDetermined -> triggers system request prompt
        model.handleMicrophoneAction()
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(perms.micRequestCount, 1)
        XCTAssertTrue(model.snapshot.microphoneGranted)
        XCTAssertTrue(perms.openedPanes.isEmpty)

        // Speech is denied -> opens Privacy_SpeechRecognition pane directly
        model.handleSpeechAction()
        XCTAssertEqual(perms.speechRequestCount, 0)
        XCTAssertEqual(perms.openedPanes, [.speechRecognition])

        // Accessibility -> prompts AX trust AND opens Privacy_Accessibility pane
        model.handleAccessibilityAction()
        XCTAssertEqual(perms.accessibilityPromptCount, 1)
        XCTAssertEqual(perms.openedPanes, [.speechRecognition, .accessibility])
    }

    @MainActor
    func testSetupWindowTransitionsToAllGrantedAndAutoCloses() async {
        let perms = FakePermissions(micStatus: .granted, speechStatus: .granted, accessibility: false)
        let model = PermissionsSetupModel(permissionProvider: perms, autoPasteEnabled: true, autoCloseDelaySeconds: 0.08)
        var closeCalls = 0
        model.onRequestCloseWindow = { closeCalls += 1 }

        XCTAssertTrue(model.evaluateLaunchPresentation())
        XCTAssertTrue(model.isVisible)
        XCTAssertFalse(model.isAllGrantedCelebration)

        // Grant the final permission and poll
        perms.snapshot = PermissionSnapshot(
            microphoneStatus: .granted,
            speechStatus: .granted,
            accessibilityGranted: true
        )
        model.refreshStatus()

        XCTAssertTrue(model.isAllGrantedCelebration)
        XCTAssertTrue(model.isVisible)

        // Wait for auto-close delay
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertFalse(model.isVisible)
        XCTAssertEqual(closeCalls, 1)
    }

    @MainActor
    func testPressingHotkeyWithMissingPermissionsOpensSetupWindow() async {
        let engine = FakeSpeechEngine()
        let perms = FakePermissions(mic: false, speech: true, accessibility: true)
        let inserter = FakeTextInserter()
        let coordinator = AppCoordinator(
            speechEngine: engine,
            permissionProvider: perms,
            textInserter: inserter,
            startHotkeyMonitor: false,
            autoPresentPermissionsOnLaunch: false,
            defaults: makeTestDefaults()
        )

        XCTAssertFalse(coordinator.permissionsSetupModel.isVisible)

        coordinator.beginDictation()
        await coordinator.waitForIdle()

        XCTAssertEqual(engine.startCount, 0)
        XCTAssertFalse(engine.isCapturing)
        XCTAssertTrue(coordinator.permissionsSetupModel.isVisible)
    }

    // MARK: Overlay presentation and aurora motion

    func testEmptyListeningPanelRemovesInstructionalRow() {
        let metrics = NotchMetrics(
            screenFrame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
            notchWidth: 196, notchHeight: 38, hasPhysicalNotch: true
        )
        for phase: OverlayPhase in [.listening, .finalizing, .polishing] {
            let empty = NotchOverlayLayout.pillHeight(phase: phase, finalized: "", volatile: "", metrics: metrics)
            let chrome = NotchOverlayLayout.listeningChromeHeight(notchHeight: 38, hasPhysicalNotch: true)
            let oneLine = NotchOverlayLayout.pillHeight(phase: phase, finalized: "Hello", volatile: "", metrics: metrics)
            XCTAssertEqual(empty, 76
                + NotchOverlayLayout.transcriptLineHeight + 2, accuracy: 0.001)
            XCTAssertEqual(empty, oneLine, accuracy: 0.001)
        }
    }

    func testFixedPanelFitsEveryStateAndStaysAtTopOfScreen() {
        let screen = CGRect(x: -1728, y: 200.5, width: 1728, height: 1117)
        for physical in [false, true] {
            let metrics = NotchMetrics(screenFrame: screen, notchWidth: 196, notchHeight: 38, hasPhysicalNotch: physical)
            let frame = NotchOverlayLayout.fixedPanelFrame(metrics: metrics)
            XCTAssertEqual(frame.maxY, screen.maxY, accuracy: 0.001)
            XCTAssertEqual(frame.midX, screen.midX, accuracy: 1)
            let long = String(repeating: "many words of dictation ", count: 100)
            let phases: [OverlayPhase] = [
                .starting, .downloadingModel, .listening, .finalizing, .polishing,
                .copied("copy"), .inserted("insert"), .permissionRequired(["Microphone"]), .error("error")
            ]
            for phase in phases {
                let height = NotchOverlayLayout.pillHeight(phase: phase, finalized: long, volatile: "", metrics: metrics)
                XCTAssertGreaterThanOrEqual(frame.height, height + NotchOverlayLayout.auroraOverflowHeight)
                XCTAssertGreaterThanOrEqual(NotchOverlayLayout.auroraOverflowHeight, 90)
            }
            XCTAssertGreaterThanOrEqual(frame.width, NotchOverlayLayout.expandedWidth(metrics: metrics))
        }
    }

    @MainActor
    func testOverlayPanelDoesNotResizeBetweenStates() {
        let controller = NotchPanelController()
        let initial = controller.panelFrame
        controller.model.phase = .starting
        controller.repositionOnPreferredScreen()
        let shown = controller.panelFrame
        controller.model.phase = .copied("hello")
        controller.model.phase = .hidden
        XCTAssertEqual(controller.panelFrame, shown)
        if let initial, let shown {
            XCTAssertEqual(initial.height, shown.height, accuracy: 0.001)
        }
        XCTAssertEqual(controller.model.displayedPhase, .copied("hello"))
        XCTAssertEqual(shown?.maxY, controller.model.metrics.screenFrame.maxY)
    }

    @MainActor
    func testHandsFreeBadgeMatchesDeliveryMode() {
        let model = NotchOverlayModel()
        model.hotkeyBadge = HotkeyOption.leftOption.shortBadge
        XCTAssertEqual(model.handsFreeBadge, "Left ⌥ to copy · Esc cancels")
        model.autoPasteActive = true
        XCTAssertEqual(model.handsFreeBadge, "Left ⌥ to paste · Esc cancels")
    }

    func testAuroraRespondsToSpeechAndSettlesInSilence() {
        var motion = AuroraMotion()
        for _ in 0..<60 {
            motion.advance(level: 0, spectrum: nil, deltaTime: 1.0 / 60.0)
        }
        XCTAssertEqual(motion.activity, 0, accuracy: 0.001)
        XCTAssertEqual(motion.onsetCount, 0)
        let quietAmplitude = motion.amplitude
        let quietMotion = motion.motion

        for _ in 0..<6 {
            motion.advance(level: 0.9, spectrum: nil, deltaTime: 1.0 / 60.0)
        }
        XCTAssertGreaterThan(motion.activity, 0.5)
        XCTAssertGreaterThan(motion.amplitude, quietAmplitude + 0.3)
        XCTAssertEqual(motion.onsetCount, 1)
        XCTAssertGreaterThan(motion.pulse, 0)
        XCTAssertGreaterThan(motion.brightness, 1)

        for _ in 0..<54 {
            motion.advance(level: 0.9, spectrum: nil, deltaTime: 1.0 / 60.0)
        }
        XCTAssertEqual(motion.onsetCount, 1, "Sustained volume should not repeatedly trigger syllable kicks")
        XCTAssertGreaterThan(abs(motion.motion.x - quietMotion.x), 1)

        for _ in 0..<180 {
            motion.advance(level: 0, spectrum: nil, deltaTime: 1.0 / 60.0)
        }
        XCTAssertLessThan(motion.activity, 0.01)
        XCTAssertEqual(motion.amplitude, AuroraTuning.quietAmplitude, accuracy: 0.02)
        XCTAssertEqual(motion.brightness, 1, accuracy: 0.02)
    }

    func testAudioSpectrumSeparatesLowAndHighFrequencies() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
        func spectrum(_ frequency: Float) throws -> AudioSpectrum {
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2048))
            buffer.frameLength = 2048
            let samples = try XCTUnwrap(buffer.floatChannelData)[0]
            for i in 0..<2048 {
                samples[i] = 0.1 * sin(2 * Float.pi * frequency * Float(i) / 48000)
            }
            return AudioSpectrumAnalyzer().analyze(buffer)
        }
        let low = try spectrum(150)
        let high = try spectrum(7000)
        XCTAssertGreaterThan(low.low, low.high)
        XCTAssertGreaterThan(high.high, high.low)
    }

    func testUniformPaddingAndWidenedPanelForPhysicalAndVirtualNotches() {
        for (height, physical): (CGFloat, Bool) in [(38, true), (32, false)] {
            let metrics = NotchMetrics(
                screenFrame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
                notchWidth: 196, notchHeight: height, hasPhysicalNotch: physical
            )
            let width = NotchOverlayLayout.expandedWidth(metrics: metrics)
            let bounds = CGRect(x: 0, y: 0, width: width, height: 160)
            let path = NotchPillShape(topEarRadius: NotchOverlayLayout.expandedEarRadius, bottomCornerRadius: 24).path(in: bounds)
            let side = NotchOverlayLayout.horizontalPadding(metrics: metrics)
            XCTAssertEqual(NotchOverlayLayout.pillTopPadding(metrics: metrics), height)
            // The visible side walls are exactly one notch thickness from the text.
            XCTAssertTrue(path.contains(CGPoint(x: side - height + 0.5, y: 80)))
            XCTAssertFalse(path.contains(CGPoint(x: side - height - 0.5, y: 80)))
            XCTAssertTrue(path.contains(CGPoint(x: width - side + height - 0.5, y: 80)))
            XCTAssertFalse(path.contains(CGPoint(x: width - side + height + 0.5, y: 80)))
            XCTAssertEqual(width - 2 * side, NotchOverlayLayout.transcriptWidth)
            XCTAssertGreaterThan(width, 470)
            let text = NotchOverlayLayout.transcriptViewportHeight(finalized: "Hello", volatile: "")
            XCTAssertEqual(
                NotchOverlayLayout.pillHeight(phase: .listening, finalized: "Hello", volatile: "", metrics: metrics),
                height + text + height, accuracy: 0.001
            )
        }
        XCTAssertEqual(NotchOverlayLayout.panelOpacity(progress: 0), 1)
        XCTAssertEqual(NotchOverlayLayout.panelOpacity(progress: 1), 0.62, accuracy: 0.0001)
        var previous = 1.0
        for step in 1...100 {
            let value = NotchOverlayLayout.panelOpacity(progress: Double(step) / 100)
            XCTAssertLessThanOrEqual(value, previous)
            previous = value
        }
    }

    func testAuroraColorFollowsVolumeAndLingersAfterSpeech() {
        var motion = AuroraMotion()
        XCTAssertEqual(motion.saturation, 0)
        XCTAssertEqual(motion.colorIntensity, 1)
        for _ in 0..<12 {
            motion.advance(level: 0.95, spectrum: nil, deltaTime: 1.0 / 60.0)
        }
        XCTAssertGreaterThan(motion.saturation, 1.0)
        XCTAssertLessThanOrEqual(motion.saturation, AuroraTuning.loudSaturation)
        XCTAssertGreaterThan(motion.colorIntensity, 1)
        let loud = motion.saturation
        for _ in 0..<15 {
            motion.advance(level: 0, spectrum: nil, deltaTime: 1.0 / 60.0)
        }
        XCTAssertLessThan(motion.saturation, loud)
        XCTAssertGreaterThan(motion.saturation, 0.3)
        for _ in 0..<240 {
            motion.advance(level: 0, spectrum: nil, deltaTime: 1.0 / 60.0)
        }
        XCTAssertEqual(motion.saturation, 0, accuracy: 0.001)
        for _ in 0..<120 {
            motion.advance(level: 0.07, spectrum: nil, deltaTime: 1.0 / 60.0)
        }
        XCTAssertEqual(motion.saturation, 0, accuracy: 0.001)
    }

}


@MainActor
extension TideTests {
    func testHelpReflectsLiveCoordinatorSettings() {
        let standard = UserDefaults.standard
        let keys = [HotkeyPreferences.key, HotkeyPreferences.explicitKey]
        let saved = keys.map { standard.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) {
                if let value {
                    standard.set(value, forKey: key)
                } else {
                    standard.removeObject(forKey: key)
                }
            }
        }

        let permissions = FakePermissions()
        let coordinator = AppCoordinator(
            speechEngine: FakeSpeechEngine(),
            permissionProvider: permissions,
            textInserter: FakeTextInserter(),
            startHotkeyMonitor: false,
            defaults: makeTestDefaults()
        )
        coordinator.selectedHotkey = .optionSpace
        coordinator.autoPasteEnabled = false
        coordinator.smartCorrectionsEnabled = false

        var help = TideHelpContent(coordinator: coordinator)
        XCTAssertTrue(help.hold.contains("Option + Space"))
        XCTAssertEqual(help.deliveryTitle, "Your text — Copied")
        XCTAssertEqual(help.smartTitle, "Smart corrections — Off")
        XCTAssertEqual(help.engine, "Fake Speech Engine")

        coordinator.selectedHotkey = .rightCommand
        coordinator.autoPasteEnabled = true
        coordinator.smartCorrectionsEnabled = true
        help = TideHelpContent(coordinator: coordinator)
        XCTAssertTrue(help.hold.contains("Right Command (⌘)"))
        XCTAssertTrue(help.handsFree.contains("Right Command"))
        XCTAssertEqual(help.deliveryTitle, "Your text — Auto-paste on")
        XCTAssertNotEqual(help.smartTitle, "Smart corrections — Off")

        permissions.snapshot = PermissionSnapshot(
            microphoneGranted: true, speechGranted: true, accessibilityGranted: false
        )
        coordinator.refreshPermissionStatus()
        help = TideHelpContent(coordinator: coordinator)
        XCTAssertTrue(help.delivery.contains("Accessibility"))
    }
}
