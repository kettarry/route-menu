import Foundation
import XCTest
@testable import RouteMenu

final class RouterProfileTests: XCTestCase {
    @MainActor func testNewInstallOpensSettingsAndLegacyStateMigrates() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let profile = try RouterProfile.load(from: defaults, cacheRoot: root)
        XCTAssertEqual(profile.endpoint.host, "")
        let model = Workflow(profile: profile)
        await model.start()
        XCTAssertTrue(model.showsSettings)
        XCTAssertFalse(model.online)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        try Data().write(to: root.appendingPathComponent("keenetic-giga-v1.previous"))
        XCTAssertEqual(try RouterProfile.load(from: defaults, cacheRoot: root), .legacy)

        var next = RouterProfile(endpoint: SSHEndpoint(host: "router.example", user: "admin", port: "2222"))
        next.layout.kvasEnabled = false
        try model.configure(next, defaults: defaults)
        XCTAssertEqual(try RouterProfile.load(from: defaults, cacheRoot: root), next)
        XCTAssertEqual(model.targets, [.include, .exclude])
        XCTAssertEqual(model.target, .include)
        XCTAssertFalse(model.showsSettings)
        XCTAssertTrue(model.rulesReadOnly)
        XCTAssertNil(model.ruleSnapshot)
    }

    func testCacheIsScopedToEndpointAndLayoutWithLegacyCompatibility() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let digest = String(repeating: "a", count: 64)
        let bytes = Data("profiles\t\(digest)\n1\thosts.list\t\ni\tnfqws/user.list\t\na\tnfqws/auto.list\t\ne\tnfqws/exclude.list\t\n".utf8)
        try bytes.write(to: root.appendingPathComponent("keenetic-giga-v1.snapshot"))
        let old = try await RouterProfile.legacy.snapshotCache(root: root).offline()
        XCTAssertNotNil(old)
        var profile = RouterProfile(endpoint: SSHEndpoint(host: "router"))
        let first = try await profile.snapshotCache(root: root).offline()
        XCTAssertNil(first)
        let dir = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .first { $0.hasDirectoryPath })
        try bytes.write(to: dir.appendingPathComponent("rules-v1.snapshot"))
        let cached = try await profile.snapshotCache(root: root).offline()
        XCTAssertNotNil(cached)
        profile.endpoint.port = "2222"
        let otherPort = try await profile.snapshotCache(root: root).offline()
        XCTAssertNil(otherPort)
        profile.endpoint.port = ""
        profile.layout.kvasList = "custom/hosts"
        let otherLayout = try await profile.snapshotCache(root: root).offline()
        XCTAssertNil(otherLayout)
    }

    func testRejectsMalformedEndpointBeforeSSH() {
        for host in ["", "-config", "name with spaces", "host\n", "user@host", "host/dir", "example:::bad", "::1\0bad"] {
            XCTAssertThrowsError(try SSHEndpoint(host: host).validate(), host)
        }
        for port in ["0", "65536", "abc", "-1", " 22"] {
            XCTAssertThrowsError(try SSHEndpoint(host: "router", port: port).validate(), port)
        }
        XCTAssertThrowsError(try SSHEndpoint(host: "router", user: "a@b").validate())
    }

    func testEndpointOptionsRespectSSHConfigAndIPv6() throws {
        let alias = SSHEndpoint(host: "office-router")
        try alias.validate()
        XCTAssertTrue(alias.options.isEmpty)
        let address = SSHEndpoint(host: "2001:db8::1", user: "admin", port: "2222")
        try address.validate()
        XCTAssertEqual(address.options, ["-l", "admin", "-p", "2222"])
        XCTAssertEqual(address.label, "admin@[2001:db8::1]:2222")
        XCTAssertNotEqual(try alias.preferenceKey, try address.preferenceKey)
    }
}
