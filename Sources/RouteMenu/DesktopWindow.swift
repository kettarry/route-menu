import AppKit
import SwiftUI
#if RELEASE_UPDATER
import Sparkle
#endif

@main enum EntryPoint {
    @MainActor static func main() {
        if ProcessInfo.processInfo.environment["ROUTEMENU_ASKPASS"] == "1" {
            exit(PasswordPrompt.answer())
        }
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let delegate = DesktopDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor final class DesktopDelegate: NSObject, NSApplicationDelegate {
    private let workflow = Workflow.application()
    private lazy var desktop = DesktopWindow(model: workflow)
    private var statusItem: NSStatusItem?

    #if RELEASE_UPDATER
    private lazy var updateController = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)

    @objc private func toggleAutomaticChecks(_ item: NSMenuItem) {
        updateController.updater.automaticallyChecksForUpdates.toggle()
    }
    #endif

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.installMenu { appMenu in
            #if RELEASE_UPDATER
            updateController.startUpdater()
            appMenu.addItem(withTitle: "Проверить обновления…",
                            action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
                            keyEquivalent: "").target = updateController
            let automatic = appMenu.addItem(withTitle: "Проверять обновления автоматически",
                                            action: #selector(toggleAutomaticChecks(_:)), keyEquivalent: "")
            automatic.target = self
            appMenu.addItem(.separator())
            #endif
        }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: "Открыть RouteMenu")
        item.button?.image?.isTemplate = true
        item.button?.toolTip = "Открыть RouteMenu"
        item.button?.target = self
        item.button?.action = #selector(showWindow)
        statusItem = item
        showWindow()
        Task { await workflow.start() }
    }

    @objc func showWindow() {
        desktop.show()
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        workflow.busy == nil ? .terminateNow : .terminateCancel
    }

    static func installMenu(addUpdateItems: (NSMenu) -> Void = { _ in }) {
        let main = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let menu = NSMenu(title: title)
            main.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
            return menu
        }
        let app = submenu("RouteMenu")
        addUpdateItems(app)
        app.addItem(withTitle: "Завершить RouteMenu", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = submenu("Правка")
        edit.addItem(withTitle: "Вырезать", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Копировать", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Вставить", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Выбрать всё", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let window = submenu("Окно")
        window.addItem(withTitle: "Открыть RouteMenu", action: #selector(showWindow), keyEquivalent: "1").target = NSApp.delegate
        window.addItem(withTitle: "Свернуть", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Закрыть", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        NSApp.windowsMenu = window
        NSApp.mainMenu = main
    }
}

#if RELEASE_UPDATER
extension DesktopDelegate: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleAutomaticChecks(_:)) {
            item.state = updateController.updater.automaticallyChecksForUpdates ? .on : .off
        }
        return true
    }
}
#endif

@MainActor final class DesktopWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    private let model: Workflow
    private var pasteShortcut: FieldEditorPasteShortcut?
    private var polling: Task<Void, Never>?

    init(model: Workflow) {
        self.model = model
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 660),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "RouteMenu"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: RoutePanel(model: model).ignoresSafeArea(.container, edges: .top))
        window.contentMinSize = NSSize(width: 780, height: 500)
        window.center()
        window.setFrameAutosaveName("RouteMenuDesktop")
        window.delegate = self
        pasteShortcut = FieldEditorPasteShortcut(window: window)
    }

    func show() {
        let opening = !window.isVisible || window.isMiniaturized
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        if opening { Task { await model.rulesDidOpen() } }
        if polling == nil {
            polling = Task { [weak self] in
                while !Task.isCancelled {
                    if let self, self.window.isVisible, !self.window.isMiniaturized, !NSApp.isHidden {
                        await self.model.refreshHealthIfNeeded()
                    }
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        polling?.cancel()
        polling = nil
    }
}
