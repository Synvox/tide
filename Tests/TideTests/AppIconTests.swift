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
}
