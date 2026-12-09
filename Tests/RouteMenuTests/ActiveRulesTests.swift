import SwiftUI
import XCTest
@testable import RouteMenu

private func snapshotData(_ rows: String, group: String? = nil) -> Data {
    var files = [("1", "hosts.list", "*one.example\n"), ("i", "nfqws/user.list", rows),
                 ("0", "nfqws/exclude.list", ""), ("0", "nfqws/auto.list", "")]
    if let group { files.append(("i", "nfqws/include/razer", group)) }
    let body = files.map { flag, path, text in
        flag + "\t" + path + "\t" + Data(text.utf8).base64EncodedString() + "\n"
    }.joined()
    return Data(body.utf8)
}

private final class FakeRules: RuleManagement {
    let beforeData: Data
    let afterData = snapshotData("keep.example\n")
    let before: RouterSnapshot
    var removed: [ActiveRule] = []
    var removedLists: [String] = []
    var reads = 0
    var failWrite = false
    var failRefresh = false

    init(group: String? = nil) throws {
        beforeData = snapshotData("razer.com\nkeep.example\n", group: group)
        before = try RouterSnapshot(data: beforeData)
    }
    func apply(_ rules: [DomainRule], target: RuleTarget, group: String?, snapshot: RouterSnapshot) async throws {
        if failWrite { throw RouteError("Ошибка применения") }
    }
    func readRuleData() async throws -> Data {
        reads += 1
        if failRefresh && reads > 1 { throw RouteError("SSH недоступен") }
        return (!removed.isEmpty || !removedLists.isEmpty) && !failWrite ? afterData : beforeData
    }
    func removeList(_ path: String, snapshot: RouterSnapshot) async throws {
        XCTAssertEqual(snapshot.revision, before.revision)
        removedLists.append(path)
    }
    func remove(_ rule: ActiveRule, snapshot: RouterSnapshot) async throws {
        XCTAssertEqual(snapshot.revision, before.revision)
        removed.append(rule)
        if failWrite { throw RouteError("Список уже изменился") }
    }
}

private actor TestGate {
    private var open = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if open { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func signal() {
        open = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}

private actor ChangingRouter: RuleManagement {
    let entered = TestGate(), release = TestGate()
    var bytes = snapshotData("old.example\n")
    var reads = 0

    func readRuleData() async throws -> Data {
        let captured = bytes
        reads += 1
        if reads == 1 { await entered.signal(); await release.wait() }
        return captured
    }

    func apply(_ rules: [DomainRule], target: RuleTarget, group: String?, snapshot: RouterSnapshot) async throws {
        bytes = snapshotData("new.example\n")
    }
    func removeList(_ path: String, snapshot: RouterSnapshot) async throws { throw RouteError("unused") }
    func remove(_ rule: ActiveRule, snapshot: RouterSnapshot) async throws { throw RouteError("unused") }
}

private actor MonitoringFixture: RouterMonitoring {
    var restarts: [RouterService] = []
    func readHealth() throws -> RouterHealth {
        try RouterHealth(data: Data("HEALTH1 10 200 400 reachable running running\n".utf8))
    }
    func restart(_ service: RouterService) throws {
        restarts.append(service)
        if service == .kvas { throw RouteError("Связь прервана") }
    }
}

final class ActiveRulesTests: XCTestCase {
    @MainActor func testCancelLinkPreviewClearsAddressAndResult() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = Workflow(management: try FakeRules(), cache: RouterSnapshotCache(directory: directory))
        model.input = "https://razer.com"
        await model.inspect()
        model.manual()
        XCTAssertTrue(model.preview?.additions.isEmpty == false)
        model.cancelLinkPreview()
        XCTAssertEqual(model.input, "")
        XCTAssertNil(model.preview)
        XCTAssertEqual(model.step, .input)
    }

    @MainActor func testRestartInvalidatesPreviewAndPreservesInputEvenWhenConnectionBreaks() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = RouterSnapshotCache(directory: directory)
        let fixture = MonitoringFixture()
        let model = Workflow(management: try FakeRules(), cache: cache, monitoring: fixture)
        model.input = "razer.com"
        for service in [RouterService.nfqws, .kvas] {
            await model.refreshRules()
            await model.inspect()
            model.manual()
            XCTAssertNotNil(model.preview)
            await model.restart(service)
            XCTAssertEqual(model.input, "razer.com")
            XCTAssertNil(model.preview)
            XCTAssertNil(model.busy)
            let saved = try await cache.offline()
            XCTAssertTrue(saved?.predatesMutation == true)
            XCTAssertEqual(model.health?.cpuPercent, 10)
        }
        let restarts = await fixture.restarts
        XCTAssertEqual(restarts, [.nfqws, .kvas])
        XCTAssertEqual(model.restartMessage, "Связь прервана")
    }

    @MainActor func testOfflinePreviewCannotInvalidateCacheOrWrite() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try FakeRules()
        let cache = RouterSnapshotCache(directory: directory)
        _ = try await cache.read(from: store)
        let model = Workflow(management: store, cache: cache)
        model.input = "razer.com"
        await model.inspect()
        model.manual()
        XCTAssertTrue(model.preview?.additions.isEmpty == false)
        XCTAssertFalse(model.online)
        await model.save()
        let saved = try await cache.offline()
        XCTAssertTrue(saved?.predatesMutation == false)
    }

    @MainActor func testSnapshotSurvivesRelaunchExpiresAndIsSharedByLookup() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let store = try FakeRules()
        let cache = RouterSnapshotCache(directory: directory, clock: { start })
        let first = Workflow(management: store, cache: cache)
        await first.refreshRules()
        let second = Workflow(management: store, cache: RouterSnapshotCache(directory: directory, clock: { start.addingTimeInterval(299) }))
        await second.selectSection(.rules)
        XCTAssertTrue(second.rulesReadOnly)
        XCTAssertEqual(second.rulesReadAt, start)
        let offlineRule = try XCTUnwrap(second.ruleSnapshot?.activeRules.first { $0.pattern == "razer.com" })
        second.selectRule(offlineRule)
        XCTAssertNil(second.selectedRule)
        second.input = "razer.com"
        await second.inspect()
        XCTAssertTrue(second.hits.contains("Включение nfqws · /opt/etc/nfqws/user.list"))
        XCTAssertEqual(store.reads, 1)
        let expired = RouterSnapshotCache(directory: directory, clock: { start.addingTimeInterval(300) })
        _ = try await expired.read(from: store)
        XCTAssertEqual(store.reads, 2)
        _ = try await expired.read(from: store, force: true)
        XCTAssertEqual(store.reads, 3)
        let file = directory.appendingPathComponent("rules-v1.snapshot")
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        try Data("incomplete".utf8).write(to: file)
        let broken = try await expired.offline()
        XCTAssertNil(broken)
        _ = try await expired.read(from: store)
        XCTAssertEqual(store.reads, 4)
    }

    @MainActor func testFailedRefreshStaysReadOnlyWhenReopenedWithFreshCache() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try FakeRules()
        let model = Workflow(management: store, cache: RouterSnapshotCache(directory: directory))
        await model.selectSection(.rules)
        await model.refreshRules()
        store.failRefresh = true
        await model.refreshRules()
        await model.rulesDidOpen()
        XCTAssertTrue(model.rulesReadOnly)
        XCTAssertEqual(store.reads, 2)
        let row = try XCTUnwrap(model.ruleSnapshot?.activeRules.first { $0.canRemove })
        model.selectRule(row)
        XCTAssertNil(model.selectedRule)
        store.failRefresh = false
        await model.refreshRules()
        XCTAssertFalse(model.rulesReadOnly)
        XCTAssertEqual(store.reads, 3)
    }

    func testOlderReadCannotRepublishOverAnotherInstancesWrite() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = RouterSnapshotCache(directory: directory)
        let second = RouterSnapshotCache(directory: directory)
        let store = ChangingRouter()
        let snapshot = try RouterSnapshot(data: snapshotData("old.example\n"))
        let reading = Task { try await first.read(from: store, force: true) }
        await store.entered.wait()
        let attempted = TestGate()
        let writing = Task {
            await attempted.signal()
            try await second.mutate { try await store.apply([], target: .include, group: nil, snapshot: snapshot) }
        }
        await attempted.wait()
        try await Task.sleep(nanoseconds: 80_000_000)
        await store.release.signal()
        _ = try await reading.value
        try await writing.value
        let discarded = try await first.offline()
        XCTAssertTrue(discarded?.predatesMutation == true)
        let fresh = try await first.read(from: store)
        XCTAssertTrue(fresh.value.activeRules.contains { $0.pattern == "new.example" })
    }

    @MainActor func testLargeListsShowSourcesAndPageSearchResults() async throws {
        var lines = (1...2400).map { "node\($0).razer.com" }
        lines.append("razer.com")
        let db = try RouterSnapshot(data: snapshotData(lines.joined(separator: "\n") + "\n"))
        let browser = RuleBrowser()
        func loadPage() async throws -> RulePage {
            let request = browser.request(db.revision)
            await browser.load(db, for: request)
            return try XCTUnwrap(browser.result)
        }
        let initial = try await loadPage()
        XCTAssertTrue(initial.rules.isEmpty)
        XCTAssertEqual(initial.sources.map(\.count), [1, 2401])
        browser.query = "RaZeR.cOm"
        let first = try await loadPage()
        XCTAssertEqual(first.total, 2401)
        XCTAssertEqual(first.rules.count, 30)
        XCTAssertEqual(first.rules.first?.pattern, "razer.com")
        browser.page = 80
        let last = try await loadPage()
        XCTAssertEqual(last.rules.count, 1)
        browser.open("nfqws/user.list")
        let file = try await loadPage()
        XCTAssertEqual(file.number, 0)
        XCTAssertEqual(file.rules.first?.pattern, "node1.razer.com")
        browser.query = "user.list"
        let withinFile = try await loadPage()
        XCTAssertEqual(withinFile.total, 0)
        browser.open(nil)
        browser.query = "user.list"
        let global = try await loadPage()
        XCTAssertEqual(global.total, 2401)
        browser.source = .kvas
        browser.query = "razer"
        let empty = try await loadPage()
        XCTAssertEqual(empty.total, 0)
    }

    @MainActor func testEscapeReturnsToSearchAndDismissesRemovalFirst() async throws {
        _ = NSApplication.shared
        let store = try FakeRules(group: (0..<65).map { "node\($0).example.com" }.joined(separator: "\n"))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = Workflow(management: store, cache: RouterSnapshotCache(directory: directory))
        await model.refreshRules()
        let browser = RuleBrowser()
        browser.query = "example.com"
        browser.page = 1
        let file = "nfqws/include/razer"
        browser.open(file)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 480),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: ActiveRulesView(model: model, browser: browser))
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }

        func waitUntil(_ condition: () -> Bool) async throws {
            for _ in 0..<100 {
                if condition() { return }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTFail("Обработчик Esc не перешёл в ожидаемое состояние")
        }
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))
        try await waitUntil { (window.firstResponder as? NSTextView)?.isFieldEditor == true }
        NSApp.sendEvent(escape)
        try await waitUntil { browser.path == nil }
        XCTAssertEqual(browser.query, "example.com")
        XCTAssertEqual(browser.page, 1)

        browser.open(file)
        let list = try XCTUnwrap(model.ruleSnapshot?.activeLists.first { $0.path == file })
        model.selectListForRemoval(list)
        try await waitUntil { (window.firstResponder as? NSTextView)?.isFieldEditor != true }
        NSApp.sendEvent(escape)
        try await waitUntil { model.removal == nil }
        XCTAssertEqual(browser.path, file)
        XCTAssertTrue(store.removedLists.isEmpty)
    }

    @MainActor func testCancelKeepsRuleAndConfirmationRefreshesSelectedFile() async throws {
        let store = try FakeRules()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = Workflow(management: store, cache: RouterSnapshotCache(directory: directory))
        await model.selectSection(.rules)
        await model.refreshRules()
        let rule = try XCTUnwrap(model.ruleSnapshot?.activeRules.first { $0.pattern == "razer.com" })
        model.selectRule(rule)
        model.cancelRemoval()
        await model.removeSelection()
        XCTAssertNil(model.busy)
        XCTAssertTrue(store.removed.isEmpty)
        model.selectRule(rule)
        await model.removeSelection()
        XCTAssertNil(model.busy)
        XCTAssertEqual(store.removed, [rule])
        XCTAssertNil(model.selectedRule)
        XCTAssertNotNil(model.rulesStatus)
        XCTAssertEqual(store.reads, 2)
        XCTAssertFalse(model.ruleSnapshot?.activeRules.contains(rule) == true)
        model.selectRule(rule)
        XCTAssertNil(model.selectedRule)
    }

    @MainActor func testRemoveWholeListIsSeparateFromRemovingOneRule() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try FakeRules(group: (1...50).map { "node\($0).razer.com" }.joined(separator: "\n"))
        let model = Workflow(management: store, cache: RouterSnapshotCache(directory: directory))
        await model.refreshRules()
        let group = try XCTUnwrap(model.ruleSnapshot?.activeLists.first { $0.path == "nfqws/include/razer" })
        let builtin = try XCTUnwrap(model.ruleSnapshot?.activeLists.first { $0.path == "nfqws/user.list" })
        XCTAssertEqual(group.count, 50)
        model.selectListForRemoval(builtin)
        XCTAssertNil(model.removal)
        model.selectListForRemoval(group)
        XCTAssertEqual(model.removal, .list(group))
        model.cancelRemoval()
        await model.removeSelection()
        XCTAssertNil(model.busy)
        XCTAssertTrue(store.removedLists.isEmpty)
        model.selectListForRemoval(group)
        await model.removeSelection()
        XCTAssertNil(model.busy)
        XCTAssertEqual(store.removedLists, [group.path])
        XCTAssertTrue(store.removed.isEmpty)
        XCTAssertTrue(model.ruleSnapshot?.activeLists.contains(where: { $0.path == builtin.path }) == true)
        XCTAssertFalse(model.ruleSnapshot?.activeLists.contains(group) == true)
    }

    @MainActor func testFailedWriteRefreshesAndFailedReadPreventsStaleRetry() async throws {
        let store = try FakeRules()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = Workflow(management: store, cache: RouterSnapshotCache(directory: directory))
        await model.refreshRules()
        let rule = try XCTUnwrap(model.ruleSnapshot?.activeRules.first { $0.pattern == "razer.com" })
        store.failWrite = true
        model.selectRule(rule)
        await model.removeSelection()
        XCTAssertNil(model.busy)
        XCTAssertTrue(model.rulesError?.contains("уже изменился") == true)
        XCTAssertEqual(store.reads, 2)
        XCTAssertTrue(model.ruleSnapshot?.activeRules.contains(rule) == true)
        store.failWrite = false
        store.failRefresh = true
        model.selectRule(rule)
        await model.removeSelection()
        XCTAssertNil(model.busy)
        XCTAssertTrue(model.rulesReadOnly)
        XCTAssertTrue(model.showsPreviousRules)
        XCTAssertNotNil(model.ruleSnapshot)
        XCTAssertNotNil(model.rulesStatus)
        XCTAssertTrue(model.rulesError?.contains("SSH недоступен") == true)
        await model.removeSelection()
        XCTAssertNil(model.busy)
        XCTAssertEqual(store.removed.count, 2)
    }
}
