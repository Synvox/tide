import AppKit
import Carbon.HIToolbox
import CoreGraphics
import XCTest
@testable import Tide

@MainActor
private final class HotkeyTestPermissions: PermissionProviding {
    var snapshot: PermissionSnapshot

    init(input: PermissionStatus = .denied) {
        snapshot = PermissionSnapshot(
            microphoneStatus: .granted,
            speechStatus: .granted,
            accessibilityGranted: false,
            inputMonitoringStatus: input
        )
    }

    func refresh() {}
    func requestMicrophoneIfNeeded() async -> Bool { true }
    func requestSpeechRecognitionIfNeeded() async -> Bool { true }
    func promptAccessibility() {}
    func requestInputMonitoring() {}
    func openSystemSettings(_ pane: PermissionPane) {}
}

@MainActor
private final class FakeListener {
    var state: HotkeyTapState = .enabled
    var access = HotkeyInputAccess(inputMonitoring: true, accessibility: false)
    var time: TimeInterval = 0
    var enableCount = 0
    var recreateCount = 0
    var enableWorks = true
    var recreateWorks = true

    lazy var controller = HotkeyRecoveryController(
        state: { [unowned self] in self.state },
        enable: { [unowned self] in
            self.enableCount += 1
            if self.enableWorks { self.state = .enabled }
        },
        recreate: { [unowned self] in
            self.recreateCount += 1
            self.state = self.recreateWorks ? .enabled : .disabled
        },
        access: { [unowned self] in self.access },
        now: { [unowned self] in self.time }
    )

    init(state: HotkeyTapState = .enabled) {
        self.state = state
    }
}

final class HotkeyDefaultsAndRecoveryTests: XCTestCase {
    private func withDefaults(_ body: (UserDefaults) -> Void) {
        let name = "TideHotkeyTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        body(defaults)
    }

    @MainActor
    func testLeftOptionIsDefaultEverywhereWithoutSavingIt() {
        withDefaults { defaults in
            XCTAssertEqual(HotkeyOption.defaultHotkey, .leftOption)
            XCTAssertEqual(HotkeyPreferences.load(from: defaults), .leftOption)
            XCTAssertEqual(PushToTalkStateMachine().hotkey, .leftOption)
            XCTAssertNil(defaults.object(forKey: HotkeyPreferences.key))
        }
        XCTAssertEqual(HotkeyOption.menuOptions.first, .leftOption)
        XCTAssertEqual(Set(HotkeyOption.menuOptions), Set(HotkeyOption.allCases))
        XCTAssertEqual(HotkeyOption.leftOption.menuTitle, "Left Option (⌥) — Default")
        XCTAssertEqual(HotkeyOption.rightOption.menuTitle, "Right Option (⌥)")
        let setup = PermissionsSetupModel(permissionProvider: HotkeyTestPermissions())
        XCTAssertEqual(setup.hotkey, .leftOption)
        XCTAssertEqual(setup.hotkeyName, "Left Option")
        XCTAssertEqual(NotchOverlayModel().hotkeyBadge, HotkeyOption.leftOption.shortBadge)
    }

    func testDefaultHotkeyRespondsToLeftOptionAndIgnoresRightOption() {
        var machine = PushToTalkStateMachine()
        XCTAssertEqual(
            machine.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), flags: .maskAlternate, now: 1),
            .ignore
        )
        XCTAssertEqual(
            machine.handleFlagsChanged(keyCode: UInt16(kVK_Option), flags: .maskAlternate, now: 2),
            .startRecording
        )
        XCTAssertEqual(
            machine.handleFlagsChanged(keyCode: UInt16(kVK_Option), flags: [], now: 3),
            .stopAndPaste
        )
    }

    func testSavedExplicitChoicesArePreserved() {
        withDefaults { defaults in
            for choice in HotkeyOption.allCases {
                defaults.removeObject(forKey: HotkeyPreferences.explicitKey)
                defaults.set(choice.rawValue, forKey: HotkeyPreferences.key)
                XCTAssertEqual(HotkeyPreferences.load(from: defaults), choice)

                HotkeyPreferences.save(choice, to: defaults)
                XCTAssertEqual(HotkeyPreferences.load(from: defaults), choice)
            }
            defaults.set("unknown", forKey: HotkeyPreferences.key)
            XCTAssertEqual(HotkeyPreferences.load(from: defaults), .leftOption)
        }
    }

    func testAutomaticallySavedOldDefaultMigratesToLeftOption() {
        withDefaults { defaults in
            defaults.set(HotkeyOption.rightOption.rawValue, forKey: HotkeyPreferences.key)
            defaults.set(false, forKey: HotkeyPreferences.explicitKey)
            XCTAssertEqual(HotkeyPreferences.load(from: defaults), .leftOption)
            XCTAssertNil(defaults.object(forKey: HotkeyPreferences.key))

            HotkeyPreferences.save(.rightOption, to: defaults)
            XCTAssertEqual(HotkeyPreferences.load(from: defaults), .rightOption)
        }
    }

    @MainActor
    func testHealthyListenerIsLeftAlone() {
        let listener = FakeListener()
        listener.controller.reset()
        XCTAssertFalse(listener.controller.check(.periodic))
        XCTAssertEqual(listener.enableCount, 0)
        XCTAssertEqual(listener.recreateCount, 0)
    }

    @MainActor
    func testDisabledListenerIsReenabled() {
        for trigger in [HotkeyRecoveryTrigger.periodic, .disabledBySystem] {
            let listener = FakeListener()
            listener.controller.reset()
            listener.state = .disabled
            XCTAssertTrue(listener.controller.check(trigger))
            XCTAssertEqual(listener.state, .enabled)
            XCTAssertEqual(listener.enableCount, 1)
            XCTAssertEqual(listener.recreateCount, 0)
        }
    }

    @MainActor
    func testUnrecoverableOrInvalidListenerIsRecreated() {
        for initial in [HotkeyTapState.disabled, .invalid, .missing] {
            let listener = FakeListener()
            listener.controller.reset()
            listener.enableWorks = false
            listener.state = initial
            listener.controller.check(.periodic)
            XCTAssertEqual(listener.state, .enabled)
            XCTAssertEqual(listener.recreateCount, 1)
        }
    }

    @MainActor
    func testWakeAndUnlockRecreateEvenAnApparentlyEnabledListener() {
        let listener = FakeListener()
        listener.controller.reset()
        listener.controller.check(.systemResume)
        XCTAssertEqual(listener.recreateCount, 1)
        XCTAssertEqual(listener.state, .enabled)
    }

    @MainActor
    func testPermissionGrantedAfterLaunchImmediatelyRecreatesListener() {
        let listener = FakeListener(state: .disabled)
        listener.access.inputMonitoring = false
        listener.enableWorks = false
        listener.recreateWorks = false
        listener.controller.reset()

        listener.time = 3
        listener.controller.check(.periodic)
        XCTAssertEqual(listener.recreateCount, 0, "Retries are throttled while permission is missing")

        listener.access.inputMonitoring = true
        listener.recreateWorks = true
        listener.time = 4
        listener.controller.check(.periodic)
        XCTAssertEqual(listener.recreateCount, 1)
        XCTAssertEqual(listener.state, .enabled)
        XCTAssertFalse(listener.access.accessibility)
    }

    @MainActor
    func testFailedListenerRetriesPeriodically() {
        let listener = FakeListener(state: .missing)
        listener.controller.reset()
        listener.time = HotkeyRecoveryController.retryInterval
        listener.controller.check(.periodic)
        XCTAssertEqual(listener.recreateCount, 1)
        XCTAssertEqual(listener.state, .enabled)
    }

    @MainActor
    func testSetupExplainsMissingInputMonitoringAndRecovers() {
        let permissions = HotkeyTestPermissions(input: .denied)
        let setup = PermissionsSetupModel(permissionProvider: permissions)
        var unavailable = true
        setup.checkHotkeyMonitor = { unavailable }

        XCTAssertTrue(setup.evaluateLaunchPresentation())
        XCTAssertEqual(setup.requiredPermissions, [.microphone, .speechRecognition, .keyboardMonitoring])
        XCTAssertEqual(setup.missingRequiredPermissions, [.keyboardMonitoring])
        XCTAssertTrue(setup.hotkeyWarning?.contains("Input Monitoring") == true)
        XCTAssertFalse(setup.allRequiredGranted)

        permissions.snapshot = PermissionSnapshot(
            microphoneStatus: .granted, speechStatus: .granted,
            accessibilityGranted: false, inputMonitoringStatus: .granted
        )
        setup.refreshStatus()
        // Granting permission alone doesn't mean the listener is active.
        XCTAssertFalse(setup.allRequiredGranted)
        XCTAssertTrue(setup.hotkeyWarning?.contains("Quit and reopen Tide") == true)

        unavailable = false
        setup.refreshStatus()
        XCTAssertTrue(setup.allRequiredGranted)
        XCTAssertNil(setup.hotkeyWarning)
        XCTAssertEqual(setup.requiredPermissions, [.microphone, .speechRecognition])
        setup.dismiss()
    }

    @MainActor
    func testWorkingModifierListenerDoesNotRequireInputMonitoring() {
        let setup = PermissionsSetupModel(permissionProvider: HotkeyTestPermissions(input: .denied))
        setup.checkHotkeyMonitor = { false }
        XCTAssertFalse(setup.evaluateLaunchPresentation())
        XCTAssertEqual(setup.requiredPermissions, [.microphone, .speechRecognition])
    }

    @MainActor
    func testOptionSpaceRegistrationFailureDoesNotRequestKeyboardPermission() {
        let setup = PermissionsSetupModel(
            permissionProvider: HotkeyTestPermissions(input: .denied),
            hotkey: .optionSpace
        )
        setup.setHotkeyMonitorUnavailable(true)
        XCTAssertEqual(setup.requiredPermissions, [.microphone, .speechRecognition])
        XCTAssertNotNil(setup.hotkeyWarning)
        XCTAssertFalse(setup.allRequiredGranted)
    }
    @MainActor
    func testRepeatedPermissionDisableDoesNotFlapOrRecreateEveryCheck() {
        let listener = FakeListener(state: .disabled)
        listener.access.inputMonitoring = false
        listener.controller.reset()

        listener.time = 15
        listener.controller.check(.periodic)
        XCTAssertEqual(listener.state, .enabled)
        XCTAssertTrue(listener.controller.isDegraded, "A brief enabled state is not yet a stable recovery")

        for time in [18.0, 21.0, 24.0, 27.0] {
            listener.time = time
            listener.state = .disabled
            listener.controller.check(.periodic)
            XCTAssertTrue(listener.controller.isDegraded)
        }
        XCTAssertEqual(listener.enableCount, 1)
        XCTAssertEqual(listener.recreateCount, 0)

        listener.time = 28
        listener.access.inputMonitoring = true
        listener.controller.check(.periodic)
        XCTAssertEqual(listener.recreateCount, 1)
        XCTAssertEqual(listener.state, .enabled)

        listener.time = 29.5
        listener.controller.check(.periodic)
        XCTAssertFalse(listener.controller.isDegraded)
    }

    @MainActor
    func testPermissionWarningRemainsThroughBriefApparentlyHealthyRecovery() {
        let listener = FakeListener(state: .disabled)
        listener.access.inputMonitoring = false
        listener.controller.reset()
        XCTAssertTrue(listener.controller.blockedByPermission)

        listener.time = 15
        listener.controller.check(.periodic)
        listener.time = 17
        listener.controller.check(.periodic)
        XCTAssertEqual(listener.state, .enabled)
        XCTAssertTrue(listener.controller.isDegraded)

        listener.time = 18
        listener.state = .disabled
        listener.controller.check(.periodic)
        XCTAssertTrue(listener.controller.blockedByPermission)
        XCTAssertEqual(listener.recreateCount, 0)

        listener.time = 19
        listener.access.inputMonitoring = true
        listener.controller.check(.periodic)
        XCTAssertFalse(listener.controller.blockedByPermission)
        listener.time = 21
        listener.controller.check(.periodic)
        XCTAssertFalse(listener.controller.isDegraded)
    }

    @MainActor
    func testDeliveredEventClearsPermissionWarningWithoutChangingPermissions() {
        let listener = FakeListener(state: .disabled)
        listener.access.inputMonitoring = false
        listener.controller.reset()
        listener.state = .enabled
        listener.controller.receivedEvent()
        XCTAssertFalse(listener.controller.isDegraded)
        XCTAssertFalse(listener.controller.blockedByPermission)
    }

}
