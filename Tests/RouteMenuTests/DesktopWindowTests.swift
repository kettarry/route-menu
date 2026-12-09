import AppKit
import XCTest
@testable import RouteMenu

final class DesktopWindowTests: XCTestCase {
    @MainActor func testSingleResizableWindowRetainsInputOnReopen() {
        _ = NSApplication.shared
        let model = Workflow()
        let desktop = DesktopWindow(model: model)
        let window = desktop.window
        window.alphaValue = 0
        defer { window.close() }

        desktop.show()
        XCTAssertTrue(window.isVisible)
        XCTAssertTrue(window.styleMask.contains(.resizable))
        XCTAssertTrue(window.styleMask.contains(.miniaturizable))
        model.input = "media.example.org"
        let frame = window.frame
        window.close()
        XCTAssertFalse(window.isVisible)
        desktop.show()
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(window.frame, frame)
        XCTAssertEqual(model.input, "media.example.org")
    }
}
