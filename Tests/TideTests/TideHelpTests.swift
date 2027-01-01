import XCTest
@testable import Tide

@MainActor
final class TideHelpTests: XCTestCase {
    private func content(
        hotkey: HotkeyOption = .leftOption,
        autoPaste: Bool = false,
        accessibility: Bool = true,
        smart: Bool = true,
        availability: SmartCorrectionAvailability = .available,
        engine: String = "Apple SpeechAnalyzer (On-Device)"
    ) -> TideHelpContent {
        TideHelpContent(
            hotkey: hotkey,
            autoPasteEnabled: autoPaste,
            accessibilityGranted: accessibility,
            smartCorrectionsEnabled: smart,
            smartCorrectionAvailability: availability,
            engine: engine
        )
    }

    func testDictationHelpUsesEverySelectedHotkey() {
        for hotkey in HotkeyOption.allCases {
            let help = content(hotkey: hotkey)
            XCTAssertEqual(help.hold, "Hold \(hotkey.displayName), speak, and release to finish.")
            XCTAssertTrue(help.handsFree.contains("Double-tap \(hotkey.plainName)"))
            XCTAssertTrue(help.cancel.contains("Esc"))
        }
        XCTAssertTrue(content(hotkey: .rightCommand).hold.contains("Right Command (⌘)"))
        XCTAssertFalse(content(hotkey: .rightCommand).hold.contains("Left Option"))
    }

    func testDeliveryHelpDistinguishesCopyAndAutoPaste() {
        let copy = content(autoPaste: false)
        XCTAssertEqual(copy.deliveryTitle, "Your text — Copied")
        XCTAssertTrue(copy.delivery.contains("clipboard"))
        XCTAssertTrue(copy.delivery.contains("⌘V"))

        let paste = content(autoPaste: true)
        XCTAssertEqual(paste.deliveryTitle, "Your text — Auto-paste on")
        XCTAssertTrue(paste.delivery.contains("pastes the text at your cursor"))
        XCTAssertFalse(paste.delivery.contains("Press ⌘V"))

        let fallback = content(autoPaste: true, accessibility: false)
        XCTAssertEqual(fallback.deliveryTitle, "Your text — Copied")
        XCTAssertTrue(fallback.delivery.contains("Accessibility"))
        XCTAssertTrue(fallback.delivery.contains("⌘V"))
    }

    func testCorrectionsAndSpeechEngineHelp() {
        XCTAssertEqual(content(smart: true).smartTitle, "Smart corrections — On")
        XCTAssertEqual(content(smart: false).smartTitle, "Smart corrections — Off")
        let unavailable = content(availability: .unavailable("Apple Intelligence is off"))
        XCTAssertEqual(unavailable.smartTitle, "Smart corrections — Unavailable")
        XCTAssertTrue(unavailable.smart.contains("Apple Intelligence is off."))
        let fallback = content(engine: "SFSpeechRecognizer (On-Device)")
        XCTAssertEqual(fallback.engine, "SFSpeechRecognizer (On-Device)")
        XCTAssertTrue(fallback.privacy.contains("stays on this Mac"))
    }

    func testMenuProblemAppearsOnlyWhenSomethingIsWrong() {
        let granted = PermissionSnapshot(microphoneGranted: true, speechGranted: true, accessibilityGranted: true)
        func problem(
            _ permissions: PermissionSnapshot,
            autoPaste: Bool = false,
            micMissing: Bool = false,
            hotkeyUnavailable: Bool = false
        ) -> String? {
            TideMenuProblem.title(
                permissions: permissions,
                hotkey: .leftOption,
                autoPasteEnabled: autoPaste,
                hotkeyUnavailable: hotkeyUnavailable,
                microphoneMissing: micMissing,
                hasError: false
            )
        }
        XCTAssertNil(problem(granted))
        XCTAssertEqual(problem(granted, micMissing: true), "Microphone Needed…")
        XCTAssertEqual(
            problem(PermissionSnapshot(microphoneGranted: false, speechGranted: true, accessibilityGranted: true)),
            "Microphone Permission Needed…"
        )
        XCTAssertEqual(
            problem(PermissionSnapshot(microphoneGranted: false, speechGranted: false, accessibilityGranted: true)),
            "Permissions Needed…"
        )
        let noAccessibility = PermissionSnapshot(microphoneGranted: true, speechGranted: true, accessibilityGranted: false)
        XCTAssertNil(problem(noAccessibility))
        XCTAssertEqual(problem(noAccessibility, autoPaste: true), "Accessibility Permission Needed…")
        XCTAssertEqual(problem(granted, hotkeyUnavailable: true), "Hotkey Unavailable — Set Up Tide…")
    }
}
