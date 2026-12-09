import Foundation
import XCTest
@testable import RouteMenu

private let sharedSocket = "~/.ssh/cm-keenetic-%C"

private actor MasterFixture {
    var running: Set<String>
    var occupied: Set<String>
    var starts: [String] = []
    var stops: [String] = []
    var refuseNewMaster = false
    var loginArguments: [String] = []

    init(running: Set<String> = [], occupied: Set<String> = []) {
        self.running = running
        self.occupied = occupied
    }

    func failNewMaster() { refuseNewMaster = true }

    func execute(_ args: [String], askpass: Bool) throws {
        guard let index = args.firstIndex(of: "-S") else { throw RouteError("Missing control path") }
        let path = args[index + 1]
        if args.contains("check") {
            guard running.contains(path) else { throw RouteError("Control socket unavailable") }
        } else if args.contains("exit") {
            stops.append(path)
            running.remove(path)
        } else if askpass && args.contains("-fNT") {
            starts.append(path)
            loginArguments = args
            // OpenSSH can authenticate and return success without owning a listener
            // when the requested ControlPath already exists.
            if !occupied.contains(path) && !refuseNewMaster { running.insert(path) }
        } else {
            throw RouteError("Unexpected SSH operation")
        }
    }
}

final class SSHSessionTests: XCTestCase {
    func testOfflineLaunchDoesNotStartSSHWhenNoMasterIsAvailable() async {
        let suite = UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let ssh = MasterFixture(occupied: [sharedSocket])
        let session = SSHSession(endpoint: .legacy, suiteName: suite) { try await ssh.execute($0, askpass: $1) }
        let reused = await session.reuseExisting()
        let starts = await ssh.starts
        XCTAssertFalse(reused)
        XCTAssertTrue(starts.isEmpty)
    }

    func testReusesLegacyPrivateMasterAndRejectsAnUnrelatedSavedPath() async throws {
        let suite = UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let legacy = "~/.ssh/routemenu-b-%C"
        let ssh = MasterFixture(running: [sharedSocket, legacy])
        for (saved, expected) in [(legacy, legacy), ("~/.ssh/unrelated", sharedSocket)] {
            preferences.set(saved, forKey: "activeMaster")
            let session = SSHSession(endpoint: .legacy, suiteName: suite) { try await ssh.execute($0, askpass: $1) }
            try await session.connect(force: false)
            let selected = await session.socket
            XCTAssertEqual(selected, expected)
        }
        let starts = await ssh.starts
        let stops = await ssh.stops
        XCTAssertTrue(starts.isEmpty)
        XCTAssertTrue(stops.isEmpty)
    }

    func testConnectWithStaleSharedSocketAndReuseAfterRelaunch() async throws {
        let suite = UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let ssh = MasterFixture(occupied: [sharedSocket])
        func makeSession() -> SSHSession {
            SSHSession(endpoint: .legacy, suiteName: suite) { try await ssh.execute($0, askpass: $1) }
        }
        let first = makeSession()
        try await first.connect(force: false)
        let path = await first.socket
        XCTAssertNotEqual(path, sharedSocket)
        let second = makeSession()
        try await second.connect(force: false)
        let reused = await second.socket
        let starts = await ssh.starts
        let stops = await ssh.stops
        XCTAssertEqual(reused, path)
        XCTAssertEqual(starts, [path])
        XCTAssertTrue(stops.isEmpty)
    }

    func testCustomEndpointAllowsPasswordOrKeyWhenOpeningMaster() async throws {
        let suite = UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let ssh = MasterFixture()
        let endpoint = SSHEndpoint(host: "home-router", user: "admin", port: "2222")
        let session = SSHSession(endpoint: endpoint, suiteName: suite) { try await ssh.execute($0, askpass: $1) }
        try await session.connect(force: false)
        // The fixture only accepts a new authenticated master when askpass is enabled.
        let args = await ssh.loginArguments
        XCTAssertEqual(args.last, "home-router")
        XCTAssertTrue(args.joined(separator: " ").contains("-l admin -p 2222"))
        XCTAssertTrue(args.contains("StrictHostKeyChecking=yes"))
        XCTAssertFalse(args.contains("BatchMode=yes"))
        XCTAssertFalse(args.contains(where: {
            $0.hasPrefix("PreferredAuthentications=") || $0 == "PasswordAuthentication=no" || $0 == "PubkeyAuthentication=no"
        }))
    }

    func testForceReconnectPreservesSharedMasterAndKeepsWorkingSessionOnFailure() async throws {
        let suite = UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let ssh = MasterFixture(running: [sharedSocket])
        let session = SSHSession(endpoint: .legacy, suiteName: suite) { try await ssh.execute($0, askpass: $1) }
        try await session.connect(force: false)
        let starts = await ssh.starts
        XCTAssertTrue(starts.isEmpty)

        try await session.connect(force: true)
        let first = await session.socket
        try await session.connect(force: true)
        let second = await session.socket
        XCTAssertNotEqual(first, second)
        await ssh.failNewMaster()
        do {
            try await session.connect(force: true)
            XCTFail("Unverified master accepted")
        } catch {
            let selected = await session.socket
            let running = await ssh.running
            let stops = await ssh.stops
            XCTAssertEqual(selected, second)
            XCTAssertEqual(running, [sharedSocket, second])
            XCTAssertEqual(stops, [first])
            XCTAssertEqual(UserDefaults(suiteName: suite)?.string(forKey: "activeMaster"), second)
        }
    }
}
