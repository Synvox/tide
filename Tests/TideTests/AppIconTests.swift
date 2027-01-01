import AppKit
import XCTest
@testable import Tide

final class AppIconTests: XCTestCase {
    func testAppBundleContainsTideIcon() throws {
        let bundle = Bundle.main
        XCTAssertEqual(bundle.object(forInfoDictionaryKey: "CFBundleIconName") as? String, "AppIcon")
        let icon = try XCTUnwrap(bundle.image(forResource: NSImage.Name("AppIcon")))
        var proposed = NSRect(x: 0, y: 0, width: 1024, height: 1024)
        let image = try XCTUnwrap(icon.cgImage(forProposedRect: &proposed, context: nil, hints: nil))
        XCTAssertGreaterThanOrEqual(image.width, 512)
        XCTAssertNotNil(bundle.url(forResource: "AppIcon", withExtension: "icns"))
    }

    @MainActor
    func testMenuBarIconsAreTemplateImagesWithAccessibilityDescription() {
        for recording in [false, true] {
            let name = recording ? "MenuBarIconRecording" : "MenuBarIcon"
            guard let asset = Bundle.main.image(forResource: NSImage.Name(name)) else {
                XCTFail("Missing \(name)")
                continue
            }
            XCTAssertEqual(asset.size.width, 20)
            XCTAssertEqual(asset.size.height, 18)
            let image = TideMenuBarIcon.image(recording: recording)
            XCTAssertTrue(image.isTemplate)
            XCTAssertEqual(image.accessibilityDescription, "Tide")
        }
        XCTAssertNotEqual(
            TideMenuBarIcon.image(recording: false).tiffRepresentation,
            TideMenuBarIcon.image(recording: true).tiffRepresentation
        )
    }
}
