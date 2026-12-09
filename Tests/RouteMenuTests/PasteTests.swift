import AppKit
import ObjectiveC
import XCTest
@testable import RouteMenu

final class PasteTests: XCTestCase {
    // Replace paste: only during synthetic events in this test process. No test
    // needs to read, save, or overwrite the user's clipboard.
    @MainActor private static func checkPaste(in window: NSWindow) throws {
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        XCTAssertTrue(editor.isFieldEditor)
        editor.string = "aXXz"
        editor.setSelectedRange(NSRange(location: 1, length: 2))

        let method = try XCTUnwrap(class_getInstanceMethod(type(of: editor), #selector(NSText.paste(_:))))
        let fakePaste: @convention(block) (NSTextView, AnyObject?) -> Void = { receiver, _ in
            receiver.insertText("test", replacementRange: receiver.selectedRange())
        }
        let replacement = imp_implementationWithBlock(fakePaste)
        let original = method_setImplementation(method, replacement)
        defer {
            method_setImplementation(method, original)
            imp_removeBlock(replacement)
        }

        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9))
        NSApp.sendEvent(event)
        XCTAssertEqual(editor.string, "atestz")
    }

    @MainActor func testPasteInDomainWindowWithNoActiveEditMenu() async throws {
        let app = NSApplication.shared
        let previousMenu = app.mainMenu
        app.mainMenu = nil
        defer { app.mainMenu = previousMenu }
        try await checkDomainWindow()
    }

    @MainActor func testPasteInDomainWindowWithEditMenu() async throws {
        let app = NSApplication.shared
        let previousMenu = app.mainMenu
        DesktopDelegate.installMenu()
        defer { app.mainMenu = previousMenu }
        try await checkDomainWindow()
    }

    @MainActor private func checkDomainWindow() async throws {
        let workflow = Workflow()
        let desktop = DesktopWindow(model: workflow)
        desktop.window.alphaValue = 0
        desktop.show()
        defer { desktop.window.close() }
        for _ in 0..<100 where !(desktop.window.firstResponder is NSTextView) {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try Self.checkPaste(in: desktop.window)
        XCTAssertEqual(workflow.input, "atestz")
    }

    @MainActor func testPasteInPasswordPromptWithoutApplicationMenu() throws {
        let app = NSApplication.shared
        let previousMenu = app.mainMenu
        app.mainMenu = nil
        defer { app.mainMenu = previousMenu }
        var checked = false
        let timer = Timer(timeInterval: 0.05, repeats: false) { _ in
            MainActor.assumeIsolated {
                defer { app.abortModal() }
                do {
                    let window = try XCTUnwrap(app.modalWindow)
                    XCTAssertTrue(window.initialFirstResponder is NSSecureTextField)
                    try Self.checkPaste(in: window)
                    checked = true
                } catch { XCTFail(String(describing: error)) }
            }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        defer { timer.invalidate() }
        XCTAssertEqual(PasswordPrompt.answer(), 1)
        XCTAssertTrue(checked)
    }
}
