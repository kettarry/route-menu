import Foundation
import XCTest
@testable import RouteMenu

final class RouterTests: XCTestCase {
    private let example = DomainRule(host: "example.org", exact: false)

    private func snapshot() throws -> RouterSnapshot {
        let files = [
            ("hosts.list", "*music.test\nplain.test\n"),
            ("nfqws/user.list", "shared.test\nnotmusic.test.third\n"),
            ("nfqws/auto.list", ""),
            ("nfqws/exclude.list", "blocked.test\n"),
            ("nfqws/include/routemenu-manual", "^only.test\n"),
            ("nfqws/exclude/vendor", "sub.example.org\n")
        ]
        let body = files.map { path, text in
            "1\t" + path + "\t" + Data(text.utf8).base64EncodedString() + "\n"
        }.joined()
        return try RouterSnapshot(data: Data(body.utf8))
    }

    func testConfiguredKvasOnlyUsesSelectedFilesAndBackendForApplyAndRecovery() throws {
        let fixture = try RouterFixture()
        var layout = RouterLayout()
        layout.nfqwsEnabled = false
        layout.kvasList = "domains.list"
        layout.kvasGenerated = "dnsmasq.d/generated.conf"
        layout.kvasDNSConfig = "upstream.conf"
        layout.kvasIPSet = "domains"
        layout.kvasDNSServer = "192.0.2.1#5300"
        try fixture.fs.removeItem(at: fixture.dir.appendingPathComponent("etc/nfqws"))
        try fixture.write("etc/" + layout.kvasList, "untouched.example\n")
        let generated = fixture.previousDirective.replacingOccurrences(of: "unblock", with: layout.kvasIPSet)
        let side = fixture.side.replacingOccurrences(of: "127.0.0.1#9153", with: layout.kvasDNSServer)
        try fixture.write("etc/" + layout.kvasGenerated, generated)
        try fixture.write("etc/" + layout.kvasDNSConfig, side)
        let updater = try fixture.read("bin/kvas-update")
            .replacingOccurrences(of: "hosts.list", with: layout.kvasList)
            .replacingOccurrences(of: "dnsmasq.d/kvas.dnsmasq", with: layout.kvasGenerated)
            .replacingOccurrences(of: "kvas.dnsmasq", with: layout.kvasDNSConfig)
            .replacingOccurrences(of: "unblock", with: layout.kvasIPSet)
            .replacingOccurrences(of: "127.0.0.1#9153", with: layout.kvasDNSServer)
        try fixture.write("bin/kvas-update", updater, executable: true)
        let scan = try fixture.inspect(layout)
        XCTAssertEqual(scan.activeLists.map(\.path), ["hosts.list"])
        XCTAssertTrue(scan.hits("untouched.example", layout: layout).contains("kvas · /opt/etc/domains.list"))
        let script = try XCTUnwrap(Router.applyScript([example], target: .kvas, group: nil, snapshot: scan, layout: layout))
        try fixture.write("etc/" + layout.kvasDNSConfig, "# different backend\n")
        XCTAssertNotEqual(try fixture.run(script).0, 0)
        XCTAssertEqual(try fixture.read("etc/" + layout.kvasList), "untouched.example\n")
        XCTAssertEqual(try fixture.read("etc/" + layout.kvasDNSConfig), "# different backend\n")
        try fixture.write("etc/" + layout.kvasDNSConfig, side)
        try fixture.write("fail-kvas", "")
        XCTAssertNotEqual(try fixture.run(script).0, 0)
        XCTAssertEqual(try fixture.read("etc/" + layout.kvasGenerated), generated)
        XCTAssertEqual(try fixture.read("etc/" + layout.kvasDNSConfig), side)
        let applied = try fixture.run(script)
        XCTAssertEqual(applied.0, 0, String(decoding: applied.1, as: UTF8.self))
        XCTAssertEqual(try fixture.read("etc/" + layout.kvasList), "untouched.example\n*example.org\n")
        XCTAssertEqual(try fixture.read("etc/hosts.list"), "untouched.example\n")
    }

    func testCopiedKvasSideConfigCannotConfirmAppendOrLastRemoval() throws {
        for operation in ["append", "appendToEmpty", "removeLast"] {
            let fixture = try RouterFixture()
            var layout = RouterLayout()
            layout.kvasDNSConfig = "copy.conf"
            let empty = operation == "appendToEmpty"
            let hosts = empty ? "" : "untouched.example\n"
            let generated = empty ? "" : fixture.previousDirective
            let side = empty ? "" : fixture.side
            try fixture.write("etc/hosts.list", hosts)
            try fixture.write("etc/dnsmasq.d/kvas.dnsmasq", generated)
            try fixture.write("etc/kvas.dnsmasq", side)
            try fixture.write("etc/copy.conf", side)
            let scan = try fixture.inspect(layout)
            let script: String
            if operation == "removeLast" {
                let row = try XCTUnwrap(scan.activeRules.first { $0.path == "hosts.list" })
                script = try Router.removeScript(row, snapshot: scan, layout: layout)
            } else {
                script = try XCTUnwrap(Router.applyScript([example], target: .kvas, group: nil, snapshot: scan, layout: layout))
            }
            let (code, response) = try fixture.run(script)
            XCTAssertNotEqual(code, 0)
            let message = String(decoding: response, as: UTF8.self)
            XCTAssertTrue(message.contains("Требуется проверка роутера"), message)
            XCTAssertFalse(message.contains("Изменения отменены"), message)
            XCTAssertEqual(try fixture.read("etc/hosts.list"), hosts)
            XCTAssertEqual(try fixture.read("etc/copy.conf"), side)
            XCTAssertEqual(try fixture.read("etc/dnsmasq.d/kvas.dnsmasq"), generated)
            if operation == "removeLast" {
                // Both original DNS files and the list still contain the rule.
                XCTAssertTrue(try fixture.read("etc/kvas.dnsmasq").contains("untouched.example"))
            } else {
                // The unconfigured append-only file is outside the rollback.
                XCTAssertTrue(try fixture.read("etc/kvas.dnsmasq").contains(#"example\.org"#))
            }
        }
        let fixture = try RouterFixture()
        let scan = try fixture.inspect()
        let row = try XCTUnwrap(scan.activeRules.first { $0.path == "hosts.list" })
        let removed = try fixture.run(Router.removeScript(row, snapshot: scan))
        XCTAssertEqual(removed.0, 0, String(decoding: removed.1, as: UTF8.self))
        XCTAssertEqual(try fixture.read("etc/hosts.list"), "")
        XCTAssertEqual(try fixture.read("etc/dnsmasq.d/kvas.dnsmasq"), "")
        XCTAssertEqual(try fixture.read("etc/kvas.dnsmasq"), "# existing comment\n")
    }

    func testDiscoverAndOperateRenamedNfqwsWithoutKvas() throws {
        let fixture = try RouterFixture()
        let root = fixture.dir.appendingPathComponent("etc")
        let renamed = root.appendingPathComponent("filters")
        try fixture.fs.moveItem(at: root.appendingPathComponent("nfqws"), to: renamed)
        try fixture.fs.moveItem(at: renamed.appendingPathComponent("include"), to: renamed.appendingPathComponent("enabled"))
        try fixture.fs.removeItem(at: root.appendingPathComponent("hosts.list"))
        let service = try fixture.read("etc/init.d/S51nfqws")
            .replacingOccurrences(of: "nfqws/", with: "filters/")
            .replacingOccurrences(of: "filters/include", with: "filters/enabled")
        try fixture.fs.removeItem(at: root.appendingPathComponent("init.d/S51nfqws"))
        try fixture.write("etc/init.d/S92nfqws", service, executable: true)
        let cmdline = fixture.cmdline.replacingOccurrences(of: "/nfqws/", with: "/filters/")
        try fixture.write("proc/81234/cmdline", cmdline)
        var manual = RouterLayout()
        manual.includeDirectory = "enabled"
        let discovery = try Router.resource("discover", layout: manual)
        let response = try fixture.run(discovery)
        XCTAssertEqual(response.0, 0)
        XCTAssertFalse(fixture.fs.fileExists(atPath: root.appendingPathComponent(".routemenu").path))
        let found = try manual.discovered(from: response.1)
        XCTAssertFalse(found.kvasEnabled)
        XCTAssertTrue(found.nfqwsEnabled)
        XCTAssertEqual(found.nfqwsDirectory, "filters")
        XCTAssertEqual(found.nfqwsInit, "init.d/S92nfqws")
        // A whole group can be removed only if another inclusion remains in its profile.
        try fixture.write("etc/filters/enabled/keep", "keep.example\n")
        let initial = try fixture.run("cd /opt/etc && init.d/S92nfqws start")
        XCTAssertEqual(initial.0, 0)
        let scan = try fixture.inspect(found)
        let add = try XCTUnwrap(Router.applyScript([example], target: .include, group: nil, snapshot: scan, layout: found))
        let applied = try fixture.run(add)
        XCTAssertEqual(applied.0, 0, String(decoding: applied.1, as: UTF8.self))
        XCTAssertEqual(try fixture.read("etc/filters/enabled/routemenu-manual"), "example.org\n")
        let updated = try fixture.inspect(found)
        let remove = try Router.removeListScript("nfqws/include/routemenu-manual", snapshot: updated, layout: found)
        let removed = try fixture.run(remove)
        XCTAssertEqual(removed.0, 0, String(decoding: removed.1, as: UTF8.self))
        XCTAssertFalse(fixture.fs.fileExists(atPath: renamed.appendingPathComponent("enabled/routemenu-manual").path))
        try fixture.write("etc/init.d/S31nfqws", service, executable: true)
        XCTAssertNotEqual(try fixture.run(discovery).0, 0)
    }

    func testUnsafeOverlappingAndAmbiguousLayoutInputsAreRejected() throws {
        var layout = RouterLayout()
        for path in ["../other", "x//file", "/etc/passwd", "-x", "a;echo", "a/../b", "foo/.routemenu"] {
            layout.kvasList = path
            XCTAssertThrowsError(try Router.resource("snapshot", layout: layout))
        }
        layout.kvasList = layout.kvasGenerated
        XCTAssertThrowsError(try layout.validate())
        layout.kvasList = layout.nfqwsDirectory + "/user.list"
        XCTAssertThrowsError(try layout.validate())
        layout = RouterLayout()
        layout.kvasDNSServer = "127.0.0.1#0"
        XCTAssertThrowsError(try layout.validate())
        layout.kvasDNSServer = "192.0.2.1#53"
        try layout.validate()
        XCTAssertThrowsError(try layout.discovered(from: Data("nf_enabled\t1\n".utf8)))
    }

    func testSourcesAndScope() throws {
        let db = try snapshot()
        XCTAssertEqual(db.hits("x.shared.test"), ["Включение nfqws · nfqws/user.list"])
        XCTAssertFalse(db.hits("x.plain.test").isEmpty)
        XCTAssertFalse(db.hits("a.music.test").isEmpty)
        XCTAssertFalse(db.hits("notmusic.test").isEmpty)
        XCTAssertFalse(db.hits("music.test.third").isEmpty)
        XCTAssertTrue(db.hits("xmusictest.third").isEmpty)
        XCTAssertTrue(db.hits("notplain.test").isEmpty)
        XCTAssertFalse(db.conflicts([DomainRule(host: "notmusic.test", exact: true)], target: .include).isEmpty)
        XCTAssertFalse(db.conflicts([DomainRule(host: "music.test", exact: false)], target: .kvas).isEmpty)
        XCTAssertTrue(db.hits("a.only.test").isEmpty)
        XCTAssertFalse(db.hits("only.test").isEmpty)
        XCTAssertFalse(db.conflicts([example], target: .include).isEmpty)
        XCTAssertFalse(db.conflicts([DomainRule(host: "sub.blocked.test", exact: true)], target: .include).isEmpty)
    }

    func testPreviewAndWritesHaveSameTargetAndPreserveExact() throws {
        let db = try snapshot()
        let exact = DomainRule(host: "cdn.example.net", exact: true)
        XCTAssertEqual(db.unsupported([exact], target: .kvas), [exact])
        XCTAssertTrue(db.unsupported([exact, DomainRule(host: "example.net", exact: false)], target: .kvas).isEmpty)
        XCTAssertEqual(db.additions([example, exact, example], target: .kvas, group: nil), [example])
        XCTAssertEqual(db.additions([exact], target: .include, group: "music"), [exact])
        let cmd = try XCTUnwrap(Router.applyScript([example, exact], target: .include, group: "geolocation-!cn", snapshot: db))
        XCTAssertTrue(cmd.contains("destination='nfqws/include/routemenu-service-geolocation-_cn'"))
        XCTAssertTrue(cmd.contains("rules='example.org\n^cdn.example.net'"))
        XCTAssertThrowsError(try Router.applyScript([example], target: .include, group: "../evil", snapshot: db))
        XCTAssertThrowsError(try Router.applyScript([DomainRule(host: "a.test\nwhoami", exact: true)], target: .kvas, group: nil, snapshot: db))
    }

    func testActiveRulesKeepFileLineAndDirection() throws {
        let files = [
            ("1", "hosts.list", "# title\n*.Example.org # reason\n192.0.2.0/24\n192.0.2.1.example.org\n"),
            ("x", "nfqws/user.list", "RAZER.com\r\n^razer.com\n"),
            ("0", "nfqws/auto.list", "offline.example\n"),
            ("0", "nfqws/exclude.list", "")
        ]
        let data = files.map { "\($0.0)\t\($0.1)\t" + Data($0.2.utf8).base64EncodedString() + "\n" }.joined()
        let snapshot = try RouterSnapshot(data: Data(data.utf8))
        let rows = snapshot.activeRules
        XCTAssertEqual(rows.map(\.pattern), ["*.Example.org", "192.0.2.0/24", "192.0.2.1.example.org", "RAZER.com", "^razer.com"])
        XCTAssertEqual(rows.map(\.lineNumber), [2, 3, 4, 1, 2])
        XCTAssertFalse(rows[1].canRemove)
        XCTAssertThrowsError(try Router.removeScript(rows[1], snapshot: snapshot))
        XCTAssertFalse(rows[2].canRemove)
        XCTAssertTrue(rows[3].autoLearned)
        XCTAssertEqual(rows[3].roleDescription, "nfqws · включение и исключение")
    }

    func testSnapshotReaderSharesWriteLockAndDiscardsIncompleteReads() throws {
        let fixture = try RouterFixture()
        let resource = try Router.resource("snapshot")
        let scan = resource + "\nsnapshot_when_idle\n"
        let lock = fixture.dir.appendingPathComponent("lock")
        try fixture.fs.createDirectory(at: lock, withIntermediateDirectories: false)
        try fixture.write("lock/owner", "writer\n")
        let busy = try fixture.run(scan)
        XCTAssertNotEqual(busy.0, 0)
        XCTAssertFalse(String(decoding: busy.1, as: UTF8.self).contains("hosts.list"))
        XCTAssertEqual(try fixture.read("lock/owner"), "writer\n")
        try fixture.fs.removeItem(at: lock)
        for failure in ["return 1", "kill -HUP $$", "kill -TERM $$"] {
            let result = try fixture.run(resource + "\nsnapshot() { printf 'UNCOMMITTED'; \(failure); }\nsnapshot_when_idle\n")
            XCTAssertNotEqual(result.0, 0, failure)
            XCTAssertFalse(String(decoding: result.1, as: UTF8.self).contains("UNCOMMITTED"))
            XCTAssertFalse(fixture.fs.fileExists(atPath: lock.path))
        }
        let healthy = try fixture.run(scan)
        XCTAssertEqual(healthy.0, 0)
        XCTAssertFalse(try RouterSnapshot(data: healthy.1).activeLists.isEmpty)
        XCTAssertFalse(fixture.fs.fileExists(atPath: lock.path))
    }

    func testRemoveWholeGroupChecksEveryBindingAndKeepsOtherFiles() throws {
        let fixture = try RouterFixture()
        let path = "nfqws/include/razer"
        let body = (0..<50).map { "s\($0).razer.com" }.joined(separator: "\r\n") + "\n# group\n\n!unparsed"
        try fixture.write("etc/" + path, body)
        try fixture.write("etc/nfqws/include/empty", "")
        try fixture.write("etc/nfqws/exclude/keep", "razer.com\n")
        try fixture.write("multi-role", "")
        try fixture.configureGroups()
        let snapshot = try fixture.inspect()
        let group = try XCTUnwrap(snapshot.activeLists.first { $0.path == path })
        XCTAssertEqual(group.count, 51)
        XCTAssertTrue(group.canRemoveWhole)
        XCTAssertEqual(group.roleDescription, "nfqws · включение и исключение")
        let empty = try XCTUnwrap(snapshot.activeLists.first { $0.path == "nfqws/include/empty" })
        XCTAssertEqual(empty.count, 0)
        XCTAssertTrue(empty.canRemoveWhole)
        let script = try Router.removeListScript(path, snapshot: snapshot)
        let result = try fixture.run(script)
        XCTAssertEqual(result.0, 0, String(decoding: result.1, as: UTF8.self))
        XCTAssertFalse(fixture.fs.fileExists(atPath: fixture.dir.appendingPathComponent("etc/" + path).path))
        XCTAssertEqual(try fixture.read("etc/nfqws/include/empty"), "")
        XCTAssertEqual(try fixture.read("etc/nfqws/exclude/keep"), "razer.com\n")
        XCTAssertEqual(try fixture.read("etc/nfqws/user.list"), "untouched.example\n")
        XCTAssertEqual(try fixture.read("log"), "stop\nstart\n")
        XCTAssertFalse(try fixture.inspect().activeLists.contains { $0.path == path })
        XCTAssertFalse(try fixture.read("proc/81234/cmdline").contains("/" + path))
    }

    func testGroupRemovalRejectsProtectedInactiveStaleAndFinalInclusion() throws {
        let fixture = try RouterFixture()
        let path = "nfqws/include/razer"
        try fixture.write("etc/" + path, "razer.com\n")
        let inactive = try fixture.inspect()
        for disallowed in [path, "hosts.list", "nfqws/extra.list", "nfqws/auto.list", "nfqws/user.list", "nfqws/include/../user.list"] {
            XCTAssertThrowsError(try Router.removeListScript(disallowed, snapshot: inactive))
        }
        let binding = "--hostlist=\(fixture.dir.path)/etc/\(path)\0"
        try fixture.write("proc/81234/cmdline", fixture.cmdline + binding)
        let snapshot = try fixture.inspect()
        let script = try Router.removeListScript(path, snapshot: snapshot)
        let refused = try fixture.run(script)
        XCTAssertNotEqual(refused.0, 0)
        XCTAssertTrue(String(decoding: refused.1, as: UTF8.self).contains("последний включающий"))
        // Same bytes and aggregate roles. Only the binding's profile changes.
        try fixture.write("proc/81234/cmdline", binding + fixture.cmdline)
        let stale = try fixture.run(script)
        XCTAssertNotEqual(stale.0, 0)
        XCTAssertTrue(String(decoding: stale.1, as: UTF8.self).contains("изменились после просмотра"))
        XCTAssertEqual(try fixture.read("etc/" + path), "razer.com\n")
        XCTAssertFalse(fixture.fs.fileExists(atPath: fixture.dir.appendingPathComponent("log").path))
        let forged = script.replacingOccurrences(of: "destination='\(path)'", with: "destination='nfqws/user.list'")
        XCTAssertTrue(String(decoding: try fixture.run(forged).1, as: UTF8.self).contains("только файл группы"))
    }

    func testWholeGroupFailureRestoresInodeAndProtectsForeignReplacement() throws {
        let fixture = try RouterFixture()
        let path = "nfqws/exclude/razer", content = "razer.com\r\n# extra\n?!"
        let url = fixture.dir.appendingPathComponent("etc/" + path)
        try fixture.write("etc/" + path, content)
        try fixture.configureGroups()
        let script = try Router.removeListScript(path, snapshot: fixture.inspect())
        let inode = try XCTUnwrap(fixture.fs.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber)
        try fixture.write("fail-restart", "")
        let failed = try fixture.run(script)
        XCTAssertNotEqual(failed.0, 0)
        XCTAssertTrue(String(decoding: failed.1, as: UTF8.self).contains("Изменения отменены"))
        XCTAssertEqual(try fixture.fs.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber, inode)
        XCTAssertEqual(try fixture.read("etc/" + path), content)
        XCTAssertEqual(try fixture.read("log"), "stop\nstart\nstop\nstart\n")
        try fixture.write("rewrite-on-start", "")
        let conflict = try fixture.run(script)
        XCTAssertNotEqual(conflict.0, 0)
        XCTAssertTrue(String(decoding: conflict.1, as: UTF8.self).contains("Требуется проверка"))
        XCTAssertEqual(try fixture.read("etc/" + path), "new.external\n")
        XCTAssertTrue(try fixture.inspect().activeLists.contains { $0.path == path })
    }

    func testChangingGroupDuringStopCancelsWholeFileRemoval() throws {
        let fixture = try RouterFixture()
        let path = "nfqws/exclude/razer"
        try fixture.write("etc/" + path, "razer.com\n")
        try fixture.configureGroups()
        let snapshot = try fixture.inspect()
        try fixture.write("append-group-on-stop", "")
        let result = try fixture.run(Router.removeListScript(path, snapshot: snapshot))
        XCTAssertNotEqual(result.0, 0)
        XCTAssertEqual(try fixture.read("etc/" + path), "razer.com\nlate.example\n")
        XCTAssertEqual(try fixture.read("log"), "stop\nstart\n")
    }

    func testRemoveOneGroupRowAndRestartNfqws() throws {
        let fixture = try RouterFixture()
        let path = "nfqws/include/razer"
        let content = "# описáние\r\n^razer.com\r\nRAZER.com\r\nrazerapi.com\nrazerzone.com"
        try fixture.write("etc/" + path, content)
        try fixture.write("etc/nfqws/user.list", "razer.com\n")
        try fixture.write("proc/81234/cmdline", fixture.cmdline + "--hostlist=\(fixture.dir.path)/etc/\(path)\0")
        let snapshot = try fixture.inspect()
        let row = try XCTUnwrap(snapshot.activeRules.first { $0.path == path && $0.pattern == "RAZER.com" })
        let script = try Router.removeScript(row, snapshot: snapshot)
        try fixture.write("fail-restart", "")
        let failed = try fixture.run(script)
        XCTAssertNotEqual(failed.0, 0)
        XCTAssertTrue(String(decoding: failed.1, as: UTF8.self).contains("Изменения отменены"))
        XCTAssertEqual(try fixture.read("etc/" + path), content)
        XCTAssertEqual(try fixture.read("log"), "stop\nstart\nstop\nstart\n")
        try fixture.write("log", "")
        let result = try fixture.run(script)
        XCTAssertEqual(result.0, 0, String(decoding: result.1, as: UTF8.self))
        XCTAssertEqual(try fixture.read("etc/" + path), content.replacingOccurrences(of: "RAZER.com\r\n", with: ""))
        XCTAssertEqual(try fixture.read("etc/nfqws/user.list"), "razer.com\n")
        XCTAssertEqual(try fixture.read("log"), "stop\nstart\n")
        XCTAssertNotEqual(try fixture.run(script).0, 0)
        XCTAssertEqual(try fixture.read("log"), "stop\nstart\n")
    }

    func testRemoveLastEntryFromAnActiveExclusionAndExcludeStoppedKvas() throws {
        let fixture = try RouterFixture()
        try fixture.fs.removeItem(at: fixture.dir.appendingPathComponent("etc/dnsmasq.d/kvas.dnsmasq"))
        let snapshot = try fixture.inspect()
        XCTAssertFalse(snapshot.activeRules.contains { $0.path == "hosts.list" })
        let row = try XCTUnwrap(snapshot.activeRules.first { $0.path == "nfqws/extra.list" })
        XCTAssertEqual(row.roleDescription, "nfqws · исключение")
        let result = try fixture.run(Router.removeScript(row, snapshot: snapshot))
        XCTAssertEqual(result.0, 0, String(decoding: result.1, as: UTF8.self))
        XCTAssertEqual(try fixture.read("etc/nfqws/extra.list"), "")
        XCTAssertEqual(try fixture.read("log"), "stop\nstart\n")
    }

    func testRemovalRejectsNoOpStopBeforeWritingAndDuringRollback() throws {
        let fixture = try RouterFixture()
        let snapshot = try fixture.inspect()
        let row = try XCTUnwrap(snapshot.activeRules.first { $0.path == "nfqws/user.list" })
        let script = try Router.removeScript(row, snapshot: snapshot)
        try fixture.write("noop-stop", "")
        let refused = try fixture.run(script)
        XCTAssertNotEqual(refused.0, 0)
        XCTAssertTrue(String(decoding: refused.1, as: UTF8.self).contains("останов"))
        XCTAssertEqual(try fixture.read("etc/nfqws/user.list"), "untouched.example\n")
        XCTAssertEqual(try fixture.read("log"), "stop\n")

        try fixture.fs.removeItem(at: fixture.dir.appendingPathComponent("noop-stop"))
        try fixture.write("noop-recovery-stop", "")
        try fixture.write("fail-restart", "")
        let failed = try fixture.run(script)
        let message = String(decoding: failed.1, as: UTF8.self)
        XCTAssertNotEqual(failed.0, 0)
        XCTAssertTrue(message.contains("Требуется проверка роутера"))
        XCTAssertFalse(message.contains("Изменения отменены"))
        let backups = try fixture.fs.contentsOfDirectory(at: fixture.dir.appendingPathComponent("etc/.routemenu"), includingPropertiesForKeys: nil)
        XCTAssertTrue(try backups.contains { try String(contentsOf: $0.appendingPathComponent("original"), encoding: .utf8) == "untouched.example\n" })
    }

    func testSuccessFromStartWithoutADaemonRestoresTheOriginalList() throws {
        let fixture = try RouterFixture()
        let snapshot = try fixture.inspect()
        let row = try XCTUnwrap(snapshot.activeRules.first { $0.path == "nfqws/user.list" })
        try fixture.write("noop-start-once", "")
        let result = try fixture.run(Router.removeScript(row, snapshot: snapshot))
        XCTAssertNotEqual(result.0, 0)
        XCTAssertTrue(String(decoding: result.1, as: UTF8.self).contains("Изменения отменены"))
        XCTAssertEqual(try fixture.read("etc/nfqws/user.list"), "untouched.example\n")
        XCTAssertEqual(try fixture.read("log"), "stop\nstart\nstart\n")
        XCTAssertFalse(fixture.fs.fileExists(atPath: fixture.dir.appendingPathComponent("stopped").path))
    }

    func testRemoveFromAutoListPreservesFinalConcurrentAppend() throws {
        let fixture = try RouterFixture()
        try fixture.write("auto-bind", "")
        try fixture.write("etc/nfqws/auto.list", "razer.com\n")
        try fixture.write("proc/81234/cmdline", fixture.cmdline + "--hostlist-auto=\(fixture.dir.path)/etc/nfqws/auto.list\0")
        let first = try fixture.inspect()
        let row = try XCTUnwrap(first.activeRules.first { $0.path == "nfqws/auto.list" })
        XCTAssertTrue(row.autoLearned)
        try fixture.write("append-on-stop", "")
        XCTAssertNotEqual(try fixture.run(Router.removeScript(row, snapshot: first)).0, 0)
        XCTAssertEqual(try fixture.read("etc/nfqws/auto.list"), "razer.com\nlate.example\n")
        XCTAssertEqual(try fixture.read("log"), "stop\nstart\n")
        try fixture.fs.removeItem(at: fixture.dir.appendingPathComponent("append-on-stop"))
        let second = try fixture.inspect()
        let selected = try XCTUnwrap(second.activeRules.first { $0.path == row.path && $0.pattern == row.pattern })
        let result = try fixture.run(Router.removeScript(selected, snapshot: second))
        XCTAssertEqual(result.0, 0, String(decoding: result.1, as: UTF8.self))
        XCTAssertEqual(try fixture.read("etc/nfqws/auto.list"), "late.example\n")
        XCTAssertEqual(try fixture.read("log"), "stop\nstart\nstop\nstart\n")
    }

    func testRemoveKvasWildcardRestoresAndAppliesBothDNSFiles() throws {
        let fixture = try RouterFixture()
        let hosts = "untouched.example\n*razer.com\n"
        let ipset = #"ipset=/:.*razer\.com:/unblock"# + "\n"
        let server = #"server=/:.*razer\.com:/127.0.0.1#9153"# + "\n"
        let side = fixture.side + server + server + "# untouched footer\n"
        try fixture.write("etc/hosts.list", hosts)
        try fixture.write("etc/kvas.dnsmasq", side)
        try fixture.write("etc/dnsmasq.d/kvas.dnsmasq", fixture.previousDirective + ipset)
        let snapshot = try fixture.inspect()
        let row = try XCTUnwrap(snapshot.activeRules.first { $0.pattern == "*razer.com" })
        let script = try Router.removeScript(row, snapshot: snapshot)
        try fixture.write("fail-dns", "")
        let failed = try fixture.run(script)
        XCTAssertNotEqual(failed.0, 0)
        XCTAssertTrue(String(decoding: failed.1, as: UTF8.self).contains("Изменения отменены"))
        XCTAssertEqual(try fixture.read("etc/hosts.list"), hosts)
        XCTAssertEqual(try fixture.read("etc/kvas.dnsmasq"), side)
        XCTAssertEqual(try fixture.read("etc/dnsmasq.d/kvas.dnsmasq"), fixture.previousDirective + ipset)
        try fixture.write("log", "")
        let removed = try fixture.run(script)
        XCTAssertEqual(removed.0, 0, String(decoding: removed.1, as: UTF8.self))
        XCTAssertEqual(try fixture.read("etc/hosts.list"), "untouched.example\n")
        XCTAssertEqual(try fixture.read("etc/kvas.dnsmasq"), fixture.side + "# untouched footer\n")
        XCTAssertEqual(try fixture.read("etc/dnsmasq.d/kvas.dnsmasq"), fixture.previousDirective)
        XCTAssertEqual(try fixture.read("log"), "dnsmasq\n")
    }

    func testNoOpDnsmasqRestartIsRejectedForRemovalAndRecovery() throws {
        let fixture = try RouterFixture()
        let snapshot = try fixture.inspect()
        let row = try XCTUnwrap(snapshot.activeRules.first { $0.path == "hosts.list" })
        let script = try Router.removeScript(row, snapshot: snapshot)
        try fixture.write("noop-dns-once", "")
        let recovered = try fixture.run(script)
        XCTAssertNotEqual(recovered.0, 0)
        XCTAssertTrue(String(decoding: recovered.1, as: UTF8.self).contains("Изменения отменены"))
        XCTAssertEqual(try fixture.read("etc/hosts.list"), "untouched.example\n")
        XCTAssertEqual(try fixture.read("etc/kvas.dnsmasq"), fixture.side)
        XCTAssertEqual(try fixture.read("etc/dnsmasq.d/kvas.dnsmasq"), fixture.previousDirective)
        try fixture.write("noop-dns", "")
        let failure = try fixture.run(script)
        let message = String(decoding: failure.1, as: UTF8.self)
        XCTAssertNotEqual(failure.0, 0)
        XCTAssertTrue(message.contains("Требуется проверка роутера"))
        XCTAssertFalse(message.contains("Изменения отменены"))
    }

    func testKvasRemovalDistinguishesCaseCommentsAndDuplicateRows() throws {
        let fixture = try RouterFixture()
        let upper = #"ipset=/:.*RAZER\.com:/unblock"#
        let withSpace = #"ipset=/:.*RAZER\.com :/unblock"#
        let lower = #"ipset=/:.*razer\.com:/unblock"#
        let directives = [withSpace, upper, lower, lower]
        func server(_ directive: String) -> String {
            directive.replacingOccurrences(of: "ipset=", with: "server=")
                .replacingOccurrences(of: "unblock", with: "127.0.0.1#9153")
        }
        try fixture.write("etc/hosts.list", "untouched.example\n*RAZER.com   # comment\n*RAZER.com\n*razer.com\n*razer.com\n")
        try fixture.write("etc/dnsmasq.d/kvas.dnsmasq", fixture.previousDirective + directives.joined(separator: "\n") + "\n")
        try fixture.write("etc/kvas.dnsmasq", fixture.side + directives.map(server).joined(separator: "\n") + "\n")
        for index in directives.indices {
            let snapshot = try fixture.inspect()
            let row = try XCTUnwrap(snapshot.activeRules.first { $0.path == "hosts.list" && $0.lineNumber == 2 })
            let result = try fixture.run(Router.removeScript(row, snapshot: snapshot))
            XCTAssertEqual(result.0, 0, String(decoding: result.1, as: UTF8.self))
            let remaining = directives.dropFirst(index + 1)
            let generated = try fixture.read("etc/dnsmasq.d/kvas.dnsmasq")
            XCTAssertEqual(generated, fixture.previousDirective + remaining.map { $0 + "\n" }.joined())
            let side = try fixture.read("etc/kvas.dnsmasq").split(separator: "\n").map(String.init)
            XCTAssertTrue(side.contains(server(directives[index])) == remaining.contains(directives[index]))
        }
    }

    func testShellTransactionInFixture() throws {
        let fixture = try RouterFixture()
        let dir = fixture.dir, fs = fixture.fs, cmdline = fixture.cmdline
        let previousDirective = fixture.previousDirective, side = fixture.side
        let db = try fixture.inspect()
        XCTAssertTrue(db.willRestart(target: .include, group: nil))
        XCTAssertFalse(db.willRestart(target: .kvas, group: nil))
        XCTAssertTrue(db.hits("untouched.example").contains("Включение nfqws · nfqws/user.list"))
        XCTAssertEqual(db.hits("extra.example"), ["Исключение nfqws · nfqws/extra.list"])
        try fixture.write("proc/81234/cmdline", "--qnum=200\0--hostlist=/etc/passwd\0")
        let outside = try fixture.run(Router.resource("snapshot") + "\nsnapshot")
        XCTAssertNotEqual(outside.0, 0)
        try fixture.write("proc/81234/cmdline", cmdline)
        let cmd = try XCTUnwrap(Router.applyScript([example], target: .include, group: nil, snapshot: db))
        // Simulate another writer creating identical bytes immediately before ln.
        try fixture.write("bin/ln", "#!/bin/sh\ncp \"$1\" \"$2\"\nexit 1\n", executable: true)
        XCTAssertNotEqual(try fixture.run(cmd).0, 0)
        let raced = dir.appendingPathComponent("etc/nfqws/include/routemenu-manual")
        XCTAssertEqual(try String(contentsOf: raced, encoding: .utf8), "example.org\n")
        try fs.removeItem(at: raced)
        try fs.removeItem(at: dir.appendingPathComponent("bin/ln"))
        try fixture.write("move-profile", "")
        let moved = try fixture.run(cmd)
        XCTAssertNotEqual(moved.0, 0)
        XCTAssertTrue(String(decoding: moved.1, as: UTF8.self).contains("Требуется проверка роутера"))
        XCTAssertFalse(fs.fileExists(atPath: raced.path))
        let backups = dir.appendingPathComponent("etc/.routemenu")
        let entries = try fs.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)
        XCTAssertTrue(entries.contains { fs.fileExists(atPath: $0.appendingPathComponent("bindings.recovered").path) })
        try fs.removeItem(at: dir.appendingPathComponent("move-profile"))
        try fixture.write("proc/81234/cmdline", cmdline)
        try fixture.write("log", "")
        let initial = try fixture.run(cmd)
        XCTAssertEqual(initial.0, 0, String(decoding: initial.1, as: UTF8.self))
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("log"), encoding: .utf8), "restart\n")
        let dest = dir.appendingPathComponent("etc/nfqws/include/routemenu-manual")
        XCTAssertEqual(try String(contentsOf: dest, encoding: .utf8), "example.org\n")
        XCTAssertNotEqual(try fixture.run(cmd).0, 0)
        let second = DomainRule(host: "another.example", exact: true)
        let update = try XCTUnwrap(Router.applyScript([second], target: .include, group: nil, snapshot: fixture.inspect()))
        try fixture.write("fail", "")
        XCTAssertNotEqual(try fixture.run(update).0, 0)
        XCTAssertEqual(try String(contentsOf: dest, encoding: .utf8), "example.org\n")
        let applied = try fixture.run(update)
        XCTAssertEqual(applied.0, 0, String(decoding: applied.1, as: UTF8.self))
        XCTAssertEqual(try String(contentsOf: dest, encoding: .utf8), "example.org\n^another.example\n")
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("etc/nfqws/user.list"), encoding: .utf8), "untouched.example\n")
        let kvas = try XCTUnwrap(Router.applyScript([example], target: .kvas, group: nil, snapshot: fixture.inspect()))
        try fixture.write("fail-kvas", "")
        XCTAssertNotEqual(try fixture.run(kvas).0, 0)
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("etc/hosts.list"), encoding: .utf8), "untouched.example\n")
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("etc/kvas.dnsmasq"), encoding: .utf8), side)
        for cause in ["always-fail", "lose-rule"] {
            try fixture.write(cause, "")
            XCTAssertNotEqual(try fixture.run(kvas).0, 0)
            XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("etc/dnsmasq.d/kvas.dnsmasq"), encoding: .utf8), previousDirective)
            XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("etc/kvas.dnsmasq"), encoding: .utf8), side)
            try fs.removeItem(at: dir.appendingPathComponent(cause))
        }
        try fixture.write("foreign-dns", "")
        let foreign = try fixture.run(kvas)
        XCTAssertNotEqual(foreign.0, 0)
        XCTAssertTrue(String(decoding: foreign.1, as: UTF8.self).contains("стороннее изменение DNS"))
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("etc/kvas.dnsmasq"), encoding: .utf8), "# external DNS settings\n")
        let observed = try fs.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)
        XCTAssertTrue(observed.contains { fs.fileExists(atPath: $0.appendingPathComponent("observed-side").path) })
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("etc/hosts.list"), encoding: .utf8), "untouched.example\n")
        try fs.removeItem(at: dir.appendingPathComponent("foreign-dns"))
        try fixture.write("etc/dnsmasq.d/kvas.dnsmasq", previousDirective)
        try fixture.write("etc/kvas.dnsmasq", side)
        let updatedKvas = try fixture.run(kvas)
        XCTAssertEqual(updatedKvas.0, 0, String(decoding: updatedKvas.1, as: UTF8.self))
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("etc/hosts.list"), encoding: .utf8), "untouched.example\n*example.org\n")
        let bulk = (0..<1024).map { DomainRule(host: "site\($0).bulk.test", exact: false) }
        let batch = try XCTUnwrap(Router.applyScript(bulk, target: .kvas, group: nil, snapshot: fixture.inspect()))
        let bulkResult = try fixture.run(batch)
        XCTAssertEqual(bulkResult.0, 0, String(decoding: bulkResult.1, as: UTF8.self))
        let after = try String(contentsOf: dir.appendingPathComponent("etc/kvas.dnsmasq"), encoding: .utf8)
        XCTAssertTrue(after.hasPrefix(side))
        XCTAssertEqual(after.split(separator: "\n").count, 1027)
        XCTAssertFalse(fs.fileExists(atPath: dir.appendingPathComponent("lock").path))
    }
}

private final class RouterFixture {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let fs = FileManager.default
    let previousDirective = "ipset=/untouched.example/unblock\n"
    let side = "# existing comment\nserver=/untouched.example/127.0.0.1#9153\n"
    var cmdline: String { "--qnum=200\0--hostlist=" + dir.path + "/etc/nfqws/user.list\0--new\0--hostlist-exclude=" + dir.path + "/etc/nfqws/extra.list\0" }

    init() throws {
        for path in ["etc/nfqws/include", "etc/nfqws/exclude", "etc/init.d", "etc/dnsmasq.d", "bin", "run", "proc/81234", "proc/81235", "proc/net/netfilter"] {
            try fs.createDirectory(at: dir.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        for file in ["hosts.list", "nfqws/user.list", "nfqws/exclude.list", "nfqws/auto.list"] {
            try write("etc/" + file, "untouched.example\n")
        }
        try write("bin/pidof", """
            #!/bin/sh
            if [ "$1" = dnsmasq ]; then echo 81235; exit 0; fi
            [ -f "$FAKE/stopped" ] && exit 1
            echo 81234
            """, executable: true)
        let dnsStat = ["81235", "(dnsmasq)", "S"] + Array(repeating: "0", count: 18) + ["12345"]
        try write("proc/81235/stat", dnsStat.joined(separator: " ") + "\n")
        try write("etc/nfqws/extra.list", "extra.example\n")
        try write("proc/81234/cmdline", cmdline)
        try write("proc/net/netfilter/nfnetlink_queue", "200 1234 0 2 65531 0 0 4 1\n")
        try write("run/nfqws.pid", "81234\n")
        try write("etc/init.d/S51nfqws", #"""
        #!/bin/sh
        case "$1" in
          status) echo 'Service NFQWS is running';;
          reload) echo reload >> "$FAKE/log"
                  if [ -e "$FAKE/fail" ]; then rm "$FAKE/fail"; exit 1; fi;;
          stop) echo stop >> "$FAKE/log"
                if [ -e "$FAKE/noop-stop" ]; then exit 0; fi
                touch "$FAKE/stopped"
                if [ -e "$FAKE/append-group-on-stop" ]; then echo 'late.example' >> nfqws/exclude/razer; fi
                if [ -e "$FAKE/append-on-stop" ]; then echo 'late.example' >> nfqws/auto.list; fi;;
          start|restart) echo "$1" >> "$FAKE/log"
                   if [ "$1" = restart ] && [ -e "$FAKE/noop-stop" ]; then exit 0; fi
                   if [ "$1" = start ] && [ -e "$FAKE/noop-start-once" ]; then rm "$FAKE/noop-start-once"; exit 0; fi
                   rm -f "$FAKE/stopped"
                   if [ -e "$FAKE/fail-restart" ]; then
                     rm "$FAKE/fail-restart"
                     if [ -e "$FAKE/noop-recovery-stop" ]; then touch "$FAKE/noop-stop"; fi
                     exit 1
                   fi
                   if [ -e "$FAKE/rewrite-on-start" ]; then
                     rm "$FAKE/rewrite-on-start"
                     echo 'new.external' > nfqws/exclude/razer
                   fi
                   printf '%s\0' --qnum=200 "--hostlist=$FAKE/etc/nfqws/user.list" > "$FAKE/proc/81234/cmdline"
                   if [ -e "$FAKE/multi-role" ] && [ -f nfqws/include/razer ]; then
                     printf '%s\0' "--hostlist-auto=$FAKE/etc/nfqws/include/razer" "--hostlist-exclude=$FAKE/etc/nfqws/include/razer" >> "$FAKE/proc/81234/cmdline"
                   fi
                   if [ -f "$FAKE/move-profile" ]; then
                     printf '%s\0' "--hostlist-exclude=$FAKE/etc/nfqws/extra.list" --new >> "$FAKE/proc/81234/cmdline"
                   else
                     printf '%s\0' --new "--hostlist-exclude=$FAKE/etc/nfqws/extra.list" >> "$FAKE/proc/81234/cmdline"
                   fi
                   if [ -e "$FAKE/auto-bind" ]; then
                     printf '%s\0' "--hostlist-auto=$FAKE/etc/nfqws/auto.list" >> "$FAKE/proc/81234/cmdline"
                   fi
                   for f in nfqws/include/*; do
                     [ -f "$f" ] || continue
                     printf '%s\0' "--hostlist=$FAKE/etc/$f" >> "$FAKE/proc/81234/cmdline"
                   done
                   for f in nfqws/exclude/*; do
                     [ -f "$f" ] || continue
                     printf '%s\0' "--hostlist-exclude=$FAKE/etc/$f" >> "$FAKE/proc/81234/cmdline"
                   done;;
        esac
        """#, executable: true)

        try write("etc/dnsmasq.d/kvas.dnsmasq", previousDirective)
        try write("etc/kvas.dnsmasq", side)
        try write("etc/init.d/S56dnsmasq", """
            #!/bin/sh
            echo dnsmasq >> "$FAKE/log"
            if [ -e "$FAKE/fail-dns" ]; then rm "$FAKE/fail-dns"; exit 1; fi
            if [ -e "$FAKE/noop-dns" ]; then exit 0; fi
            if [ -e "$FAKE/noop-dns-once" ]; then rm "$FAKE/noop-dns-once"; exit 0; fi
            # Reuse the pid to exercise process identity across restarts.
            stat="$FAKE/proc/81235/stat"
            awk '{$22++; print}' "$stat" > "$stat.next" && mv "$stat.next" "$stat"
            """, executable: true)
        try write("bin/kvas-update", #"""
        #!/bin/sh
        awk '
          {
            sub(/^[ \t]+/, ""); sub(/[ \t]+$/, ""); sub(/#.*/, ""); gsub(/ +/, " ")
            if ($0 == "" || $0 ~ /[0-9]{1,3}([.][0-9]{1,3}){3}/) next
          }
          /^\*/ {
            n=split(substr($0,2),parts,/[.]/); s=parts[1]
            for(i=2;i<=n;i++) s=s sprintf("%c.",92) parts[i]
            print "ipset=/:.*" s ":/unblock"; next
          }
          {print "ipset=/" $0 "/unblock"}
        ' hosts.list > dnsmasq.d/kvas.dnsmasq
        awk '{gsub(/^ipset=/,"server="); gsub("unblock$","127.0.0.1#9153"); print}' dnsmasq.d/kvas.dnsmasq >> kvas.dnsmasq
        if [ -e "$FAKE/lose-rule" ]; then sed -i '' '1d' dnsmasq.d/kvas.dnsmasq; fi
        if [ -e "$FAKE/always-fail" ]; then exit 1; fi
        if [ -e "$FAKE/foreign-dns" ]; then
          echo '# external DNS settings' > kvas.dnsmasq
          echo 'server=/thirdparty.example/192.0.2.1' >> dnsmasq.d/kvas.dnsmasq
        fi
        if [ -e "$FAKE/fail-kvas" ]; then rm "$FAKE/fail-kvas"; exit 1; fi
        """#, executable: true)

    }

    deinit { try? fs.removeItem(at: dir) }

    func write(_ relative: String, _ value: String, executable: Bool = false) throws {
        let url = dir.appendingPathComponent(relative)
        try Data(value.utf8).write(to: url)
        if executable { try fs.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
    }

    func read(_ relative: String) throws -> String {
        try String(contentsOf: dir.appendingPathComponent(relative), encoding: .utf8)
    }

    func run(_ script: String) throws -> (Int32, Data) {
        let program = script.replacingOccurrences(of: "/opt/etc", with: dir.path + "/etc")
            .replacingOccurrences(of: "/opt/var/run", with: dir.path + "/run")
            .replacingOccurrences(of: "/proc/", with: dir.path + "/proc/")
            .replacingOccurrences(of: "/opt/apps/kvas/bin/main/update", with: dir.path + "/bin/kvas-update")
            .replacingOccurrences(of: "/tmp/routemenu-lists.lock", with: dir.path + "/lock")
        let input = dir.appendingPathComponent("script")
        try Data(program.utf8).write(to: input)
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [input.path]
        var env = ProcessInfo.processInfo.environment
        env["FAKE"] = dir.path
        env["PATH"] = dir.path + "/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        process.environment = env
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, data)
    }
    func configureGroups() throws {
        let result = try run("cd /opt/etc && init.d/S51nfqws start")
        XCTAssertEqual(result.0, 0)
        try write("log", "")
    }

    func inspect(_ layout: RouterLayout = .init()) throws -> RouterSnapshot {
        let (status, bytes) = try run(Router.resource("snapshot", layout: layout) + "\nsnapshot_when_idle")
        XCTAssertEqual(status, 0, String(decoding: bytes, as: UTF8.self))
        return try RouterSnapshot(data: bytes)
    }
}
