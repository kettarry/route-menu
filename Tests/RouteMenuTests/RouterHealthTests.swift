import Foundation
import XCTest
@testable import RouteMenu

final class RouterHealthTests: XCTestCase {
    func testUnavailableReadingsRemainUnknownAndMalformedPacketsFail() throws {
        let partial = try RouterHealth(data: Data("HEALTH1 - - - unknown stopped unknown\n".utf8))
        XCTAssertNil(partial.cpuPercent)
        XCTAssertNil(partial.totalMemoryKiB)
        XCTAssertEqual(partial.internet, .unknown)
        XCTAssertEqual(partial.status(.kvas), .stopped)
        XCTAssertEqual(partial.status(.nfqws), .unknown)
        for text in ["HEALTH1 101 0 64 reachable running stopped\n",
                     "HEALTH1 1 70 64 reachable running stopped\n",
                     "HEALTH1 1 0 - reachable running stopped\n",
                     "HEALTH1 1 0 64 reachable running stopped"] {
            XCTAssertThrowsError(try RouterHealth(data: Data(text.utf8)))
        }
    }

    func testProcfsSamplesAndInternetProbeAreIndependentOfServices() throws {
        let fixture = try HealthFixture()
        defer { fixture.clean() }
        let (_, data) = try fixture.run("read_health")
        let health = try RouterHealth(data: data)
        XCTAssertEqual(health.cpuPercent, 20)
        XCTAssertEqual(health.usedMemoryKiB, 60)
        XCTAssertEqual(health.totalMemoryKiB, 100)
        XCTAssertEqual(health.internet, .reachable)
        XCTAssertEqual(health.nfqws, .running)
        XCTAssertEqual(health.kvas, .running)
        try fixture.write("bin/ping", "#!/bin/sh\nexit 1\n", executable: true)
        try fixture.write("proc/net/netfilter/nfnetlink_queue", "")
        try fixture.write("proc/meminfo", "MemTotal: 100 kB\nMemFree: 20 kB\nCached: 10 kB\nBuffers: 3 kB\n")
        let noReply = try RouterHealth(data: fixture.run("read_health").1)
        XCTAssertEqual(noReply.internet, .unreachable)
        XCTAssertEqual(noReply.usedMemoryKiB, 67)
        XCTAssertEqual(noReply.nfqws, .unknown)
        XCTAssertEqual(noReply.kvas, .running)
        XCTAssertNil(noReply.cpuPercent)
    }

    func testDelayedStopAndRecoveryAfterFailedStart() throws {
        let fixture = try HealthFixture()
        defer { fixture.clean() }
        try fixture.write("fail-next-start", "")
        let (code, response) = try fixture.run("restart_service nfqws")
        XCTAssertNotEqual(code, 0)
        XCTAssertTrue(String(decoding: response, as: UTF8.self).contains("подтверждена работа nfqws"))
        XCTAssertEqual(try String(contentsOf: fixture.dir.appendingPathComponent("actions"), encoding: .utf8), "stop\nexit\nstart\nstart\n")
        XCTAssertEqual(try fixture.run("nfqws_state").1, Data("running\n".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.dir.appendingPathComponent("lock").path))
    }

    func testKvasRejectsRetainedDaemonAndAcceptsReusedPIDWithNewStartTime() throws {
        let fixture = try HealthFixture()
        defer { fixture.clean() }
        try fixture.write("run/dnsmasq.pid", "48 49\n")
        try fixture.write("etc/init.d/S96kvas", "#!/bin/sh\necho '49 48' > \"$FIXTURE/run/dnsmasq.pid\"\n", executable: true)
        XCTAssertNotEqual(try fixture.run("restart_service kvas").0, 0)
        try fixture.write("etc/init.d/S96kvas", """
            #!/bin/sh
            echo 48 > "$FIXTURE/run/dnsmasq.pid"
            sed 's/12345$/12346/' "$FIXTURE/proc/48/stat" > "$FIXTURE/new-stat"
            mv "$FIXTURE/new-stat" "$FIXTURE/proc/48/stat"
            """, executable: true)
        XCTAssertEqual(try fixture.run("restart_service kvas").0, 0)
    }

    func testManualRestartsCheckRuntimeAndShareRulesTransactionLock() throws {
        let fixture = try HealthFixture()
        defer { fixture.clean() }
        for service in RouterService.allCases {
            let (code, response) = try fixture.run("restart_service " + service.rawValue)
            XCTAssertEqual(code, 0)
            XCTAssertEqual(response, Data("OK\n".utf8))
        }
        try fixture.write("etc/init.d/S96kvas", "#!/bin/sh\nexit 0\n", executable: true)
        XCTAssertNotEqual(try fixture.run("restart_service kvas").0, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.dir.appendingPathComponent("lock").path))
        try FileManager.default.createDirectory(at: fixture.dir.appendingPathComponent("lock"), withIntermediateDirectories: false)
        XCTAssertNotEqual(try fixture.run("restart_service nfqws").0, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.dir.appendingPathComponent("lock").path))
        XCTAssertNotEqual(try fixture.run("restart_service other").0, 0)
    }
}

private struct HealthFixture {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("routemenu-health-" + UUID().uuidString)

    init() throws {
        for folder in ["etc/init.d", "etc/dnsmasq.d", "run", "bin", "proc/42", "proc/43", "proc/48", "proc/49", "proc/net/netfilter"] {
            try FileManager.default.createDirectory(at: dir.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try write("proc/stat", "cpu 10 0 0 90 0 0 0 0 3 0\n")
        try write("proc/meminfo", "MemTotal: 100 kB\nMemFree: 20 kB\nMemAvailable: 40 kB\n")
        try write("proc/net/netfilter/nfnetlink_queue", "200 7899\n")
        for pid in ["42", "43"] { try write("proc/" + pid + "/cmdline", "nfqws\0--qnum=200\0") }
        try write("etc/dnsmasq.d/kvas.dnsmasq", "")
        try write("run/nfqws.pid", "42\n")
        try write("run/nfqws.actual", "42\n")
        try write("run/dnsmasq.pid", "48\n")
        for pid in ["48", "49"] {
            let stat = [pid, "(dnsmasq)", "S"] + Array(repeating: "0", count: 18) + ["12345"]
            try write("proc/" + pid + "/stat", stat.joined(separator: " ") + "\n")
        }
        try write("bin/pidof", "#!/bin/sh\nif [ \"$1\" = nfqws ]; then cat \"$FIXTURE/run/nfqws.actual\" 2>/dev/null; else cat \"$FIXTURE/run/$1.pid\"; fi\n", executable: true)
        try write("bin/ipset", "#!/bin/sh\necho unblock\n", executable: true)
        try write("bin/ping", "#!/bin/sh\n[ \"$5\" = 8.8.8.8 ]\n", executable: true)
        try write("bin/sleep", """
            #!/bin/sh
            echo 'cpu 30 0 0 170 0 0 0 0 15 0' > "$FIXTURE/proc/stat"
            if [ -f "$FIXTURE/stopping" ]; then
                rm "$FIXTURE/stopping" "$FIXTURE/run/nfqws.actual"
                echo exit >> "$FIXTURE/actions"
            fi
            """, executable: true)
        try write("bin/timeout", "#!/bin/sh\nshift\nexec \"$@\"\n", executable: true)
        try write("etc/init.d/S96kvas", "#!/bin/sh\n[ \"$1\" = restart ] && echo 49 > \"$FIXTURE/run/dnsmasq.pid\"\n", executable: true)
        try write("etc/init.d/S51nfqws", """
            #!/bin/sh
            echo "$1" >> "$FIXTURE/actions"
            case "$1" in
                stop) rm "$FIXTURE/run/nfqws.pid"; touch "$FIXTURE/stopping";;
                start)
                    [ ! -f "$FIXTURE/run/nfqws.actual" ] || exit 1
                    if [ -e "$FIXTURE/fail-next-start" ]; then rm "$FIXTURE/fail-next-start"; exit 1; fi
                    echo 43 > "$FIXTURE/run/nfqws.actual"; echo 43 > "$FIXTURE/run/nfqws.pid";;
                *) exit 1;;
            esac
            """, executable: true)
    }

    func clean() { try? FileManager.default.removeItem(at: dir) }

    func write(_ path: String, _ text: String, executable: Bool = false) throws {
        let url = dir.appendingPathComponent(path)
        try Data(text.utf8).write(to: url)
        if executable {
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }
    }

    func run(_ call: String) throws -> (Int32, Data) {
        let program = try (Router.resource("health") + "\n" + Router.resource("restart-service") + "\n" + call)
            .replacingOccurrences(of: "/opt/etc", with: dir.path + "/etc")
            .replacingOccurrences(of: "/opt/var/run/", with: dir.path + "/run/")
            .replacingOccurrences(of: "/proc/", with: dir.path + "/proc/")
            .replacingOccurrences(of: "/tmp/routemenu-lists.lock", with: dir.path + "/lock")
        try write("fixture.sh", program)
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [dir.appendingPathComponent("fixture.sh").path]
        process.environment = ["PATH": dir.path + "/bin:/usr/bin:/bin", "FIXTURE": dir.path]
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let bytes = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, bytes)
    }
}
