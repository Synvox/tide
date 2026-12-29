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

    func promptAccessibility() {
        accessibilityPromptCount += 1
    }

    func openSystemSettings(_ pane: PermissionPane) {
        openedPanes.append(pane)
    }
}

@MainActor
private final class FakeTextInserter: TextInserting {
    private(set) var insertedTexts: [String] = []
    var shouldSucceed = true

    @discardableResult
    func insertAtCursor(_ text: String) -> Bool {
        insertedTexts.append(text)
        return shouldSucceed
    }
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
            startHotkeyMonitor: false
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
            startHotkeyMonitor: false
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
            startHotkeyMonitor: false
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
            startHotkeyMonitor: false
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
            startHotkeyMonitor: false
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

    func testAudioLevelSmootherClampsAndPropagates() {
        var smoother = AudioLevelSmoother(barCount: 28)
        let bars = smoother.push(normalizedLevel: 1.5)
        XCTAssertEqual(bars.count, 28)
        XCTAssertTrue(bars.allSatisfy { $0 >= 0.08 && $0 <= 1.0 })
        XCTAssertGreaterThan(bars[14], bars[0])
    }

    // MARK: Permissions Onboarding Window Logic

    @MainActor
    func testSetupWindowOpensOnceOnLaunchWhenAnyPermissionMissing() {
        let perms = FakePermissions(micStatus: .granted, speechStatus: .granted, accessibility: false)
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
        let model = PermissionsSetupModel(permissionProvider: perms, autoCloseDelaySeconds: 0.08)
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
            autoPresentPermissionsOnLaunch: false
        )

        XCTAssertFalse(coordinator.permissionsSetupModel.isVisible)

        coordinator.beginDictation()
        await coordinator.waitForIdle()

        XCTAssertEqual(engine.startCount, 0)
        XCTAssertFalse(engine.isCapturing)
        XCTAssertTrue(coordinator.permissionsSetupModel.isVisible)
    }
}
