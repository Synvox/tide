import CoreGraphics
import Carbon.HIToolbox
import XCTest
@testable import NotchDictate

final class NotchDictateTests: XCTestCase {
    func testPushToTalkRightOptionStartsAndStops() {
        var sm = PushToTalkStateMachine(hotkey: .rightOption)

        // Left Option should be ignored when Right Option is selected
        XCTAssertEqual(
            sm.handleFlagsChanged(keyCode: UInt16(kVK_Option), flags: .maskAlternate),
            .ignore
        )
        XCTAssertFalse(sm.isPressed)

        // Right Option down -> start
        XCTAssertEqual(
            sm.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), flags: .maskAlternate),
            .startRecording
        )
        XCTAssertTrue(sm.isPressed)

        // Repeat while held -> ignore
        XCTAssertEqual(
            sm.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), flags: .maskAlternate),
            .ignore
        )

        // Right Option up -> stop
        XCTAssertEqual(
            sm.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), flags: []),
            .stopRecording
        )
        XCTAssertFalse(sm.isPressed)
    }

    func testPushToTalkIgnoresCommandCombo() {
        var sm = PushToTalkStateMachine(hotkey: .rightOption)
        XCTAssertEqual(
            sm.handleFlagsChanged(keyCode: UInt16(kVK_RightOption), flags: [.maskAlternate, .maskCommand]),
            .ignore
        )
        XCTAssertFalse(sm.isPressed)
    }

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
}
