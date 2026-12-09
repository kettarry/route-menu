import AppKit

// Accessory windows may receive key events without their Edit menu being active.
// Let AppKit match its localized shortcut and paste into the active selection.
@MainActor final class FieldEditorPasteShortcut {
    private let monitor: Any?

    init(window: NSWindow) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        // The modal password dialog can suppress menu actions. Use the menu for
        // shortcut matching, then send paste directly to that window’s editor.
        menu.addItem(withTitle: "Вставить", action: nil, keyEquivalent: "v")
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak window] event in
            guard let window, event.window === window, event.modifierFlags.contains(.command),
                  let editor = window.firstResponder as? NSTextView, editor.isFieldEditor, editor.isEditable,
                  menu.performKeyEquivalent(with: event)
            else { return event }
            editor.paste(nil)
            return nil
        }
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }
}
