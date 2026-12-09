import Foundation

enum RouterService: String, CaseIterable, Sendable {
    case kvas, nfqws
}

enum ServiceHealth: String, Sendable {
    case running, stopped, unknown
}

enum InternetHealth: String, Sendable {
    case reachable, unreachable, unknown
}

struct RouterHealth: Sendable {
    let cpuPercent: Int?
    let usedMemoryKiB: Int?
    let totalMemoryKiB: Int?
    let internet: InternetHealth
    let kvas: ServiceHealth
    let nfqws: ServiceHealth

    func status(_ service: RouterService) -> ServiceHealth {
        service == .kvas ? kvas : nfqws
    }

    init(cpuPercent: Int?, usedMemoryKiB: Int?, totalMemoryKiB: Int?,
         internet: InternetHealth, kvas: ServiceHealth, nfqws: ServiceHealth) {
        self.cpuPercent = cpuPercent
        self.usedMemoryKiB = usedMemoryKiB
        self.totalMemoryKiB = totalMemoryKiB
        self.internet = internet
        self.kvas = kvas
        self.nfqws = nfqws
    }

    init(data: Data) throws {
        let invalid = RouterFailure.message("Роутер вернул неполные или некорректные показатели.")
        guard data.count < 256, data.last == 10, let text = String(data: data, encoding: .utf8) else { throw invalid }
        let fields = text.dropLast().split(separator: " ", omittingEmptySubsequences: false)
        guard fields.count == 7, fields[0] == "HEALTH1",
              let internet = InternetHealth(rawValue: String(fields[4])),
              let kvas = ServiceHealth(rawValue: String(fields[5])),
              let nfqws = ServiceHealth(rawValue: String(fields[6])) else { throw invalid }
        func reading(_ value: Substring) throws -> Int? {
            if value == "-" { return nil }
            guard !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }),
                  let result = Int(value) else { throw invalid }
            return result
        }
        let cpu = try reading(fields[1]), used = try reading(fields[2]), total = try reading(fields[3])
        guard (cpu ?? 0) <= 100, (used == nil) == (total == nil),
              (total ?? 1) > 0, (used ?? 0) <= (total ?? 0) else { throw invalid }
        self.init(cpuPercent: cpu, usedMemoryKiB: used, totalMemoryKiB: total, internet: internet, kvas: kvas, nfqws: nfqws)
    }
}

extension Router {
    func readHealth() async throws -> RouterHealth {
        let script = try Self.resource("health", layout: layout) + "\nread_health\n"
        return try await RouterHealth(data: ssh.run("sh -s", input: Data(script.utf8)))
    }

    func restart(_ service: RouterService) async throws {
        let script = try Self.resource("health", layout: layout) + "\n" + Self.resource("restart-service") +
            "\nrestart_service " + service.rawValue + "\n"
        let output = try await ssh.run("sh -s", input: Data(script.utf8))
        guard output == Data("OK\n".utf8) else {
            throw RouterFailure.message("Роутер не подтвердил перезапуск. Проверьте состояние службы перед повтором.")
        }
    }
}
