import CryptoKit
import Darwin
import Foundation

private func storageID<T: Encodable>(_ value: T) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return try SHA256.hash(data: encoder.encode(value)).map { String(format: "%02x", $0) }.joined()
}

struct SSHEndpoint: Codable, Equatable, Sendable {
    var host = ""
    var user = ""
    var port = ""

    // Older versions had a single destination and a shared terminal master.
    static let legacy = SSHEndpoint(host: "keenetic-giga")
    var label: String {
        let address = host.contains(":") && !port.isEmpty ? "[\(host)]" : host
        return (user.isEmpty ? "" : user + "@") + address + (port.isEmpty ? "" : ":" + port)
    }

    func validate() throws {
        var ipv6 = in6_addr()
        let simpleHost = host.range(of: #"^[a-zA-Z0-9_][a-zA-Z0-9_.-]*\z"#, options: .regularExpression) != nil
        guard host.utf8.count <= 253, !host.utf8.contains(0),
              simpleHost || inet_pton(AF_INET6, host, &ipv6) == 1 else {
            throw RouteError("Укажите имя хоста, IP-адрес или псевдоним из SSH config.")
        }
        guard user.isEmpty || user.range(of: #"^[A-Za-z0-9_][A-Za-z0-9_.-]*\z"#, options: .regularExpression) != nil else {
            throw RouteError("Проверьте имя пользователя SSH.")
        }
        guard port.isEmpty || (port.utf8.allSatisfy { (48...57).contains($0) } && UInt16(port).map { $0 > 0 } == true) else {
            throw RouteError("Порт SSH должен быть числом от 1 до 65535.")
        }
    }

    var options: [String] {
        (user.isEmpty ? [] : ["-l", user]) + (port.isEmpty ? [] : ["-p", port])
    }

    var preferenceKey: String {
        get throws { self == .legacy ? "activeMaster" : "activeMaster." + (try storageID(self)) }
    }
}

struct RouterProfile: Codable, Equatable, Sendable {
    var endpoint = SSHEndpoint()
    var layout = RouterLayout()

    static let legacy = RouterProfile(endpoint: .legacy)
    private static let key = "routerProfile.v1"

    func validate() throws {
        try endpoint.validate()
        try layout.validate()
    }

    func save(to defaults: UserDefaults = .standard) throws {
        try validate()
        defaults.set(try JSONEncoder().encode(self), forKey: Self.key)
    }

    static func load(from defaults: UserDefaults = .standard, cacheRoot: URL = RouterSnapshotCache.root) throws -> Self {
        if let bytes = defaults.data(forKey: key) {
            let profile = try JSONDecoder().decode(Self.self, from: bytes)
            try profile.validate()
            return profile
        }
        let legacyFiles = ["keenetic-giga-v1.snapshot", "keenetic-giga-v1.previous"]
        if defaults.string(forKey: "activeMaster") != nil ||
            legacyFiles.contains(where: { FileManager.default.fileExists(atPath: cacheRoot.appendingPathComponent($0).path) }) {
            return .legacy
        }
        return Self()
    }

    func snapshotCache(root: URL = RouterSnapshotCache.root) throws -> RouterSnapshotCache {
        if self == .legacy { return RouterSnapshotCache(directory: root, basename: "keenetic-giga") }
        return RouterSnapshotCache(directory: root.appendingPathComponent(try storageID(self)))
    }
}
