import CryptoKit
import Foundation

/// Snapshot IDs are stable across different on-router layouts and old caches.
/// Only validated filesystem names, never shell commands, are configurable.
struct RouterLayout: Codable, Equatable, Sendable {
    var kvasIPSet = "unblock"
    var kvasDNSServer = "127.0.0.1#9153"
    var kvasEnabled = true
    var nfqwsEnabled = true
    var etcDirectory = "/opt/etc"
    var kvasList = "hosts.list"
    var nfqwsDirectory = "nfqws"
    var includeDirectory = "include"
    var excludeDirectory = "exclude"
    var kvasGenerated = "dnsmasq.d/kvas.dnsmasq"
    var kvasDNSConfig = "kvas.dnsmasq"
    var kvasInit = "init.d/S96kvas"
    var dnsmasqInit = "init.d/S56dnsmasq"
    var nfqwsInit = "init.d/S51nfqws"
    var kvasUpdate = "/opt/apps/kvas/bin/main/update"
    var nfqwsPID = "/opt/var/run/nfqws.pid"

    func displayPath(_ logicalPath: String) -> String {
        if logicalPath == "hosts.list" { return etcDirectory + "/" + kvasList }
        let parts = logicalPath.split(separator: "/").map(String.init)
        guard parts.first == "nfqws", parts.count >= 2 else { return logicalPath }
        let prefix = etcDirectory + "/" + nfqwsDirectory + "/"
        if parts.count == 3 {
            return prefix + (parts[1] == "include" ? includeDirectory : excludeDirectory) + "/" + parts[2]
        }
        return prefix + parts[1]
    }

    private var variables: [(String, String)] {
        [("kvas_enabled", kvasEnabled ? "1" : "0"), ("nf_enabled", nfqwsEnabled ? "1" : "0"),
         ("etc_dir", etcDirectory), ("kvas_list", kvasList), ("nf_dir", nfqwsDirectory),
         ("include_dir", includeDirectory), ("exclude_dir", excludeDirectory), ("derived", kvasGenerated),
         ("extra", kvasDNSConfig), ("kvas_init", kvasInit), ("dns_init", dnsmasqInit),
         ("nf_init", nfqwsInit), ("kvas_update", kvasUpdate), ("nf_pid", nfqwsPID)]
    }

    func validate() throws {
        for (name, value) in variables.dropFirst(2) {
            let absolute = ["etc_dir", "kvas_update", "nf_pid"].contains(name)
            let path = absolute ? value.dropFirst() : value[...]
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            guard value.hasPrefix("/") == absolute, value.utf8.count < 4096,
                  !parts.isEmpty, parts.allSatisfy({ part in
                      Router.safeFilename(String(part)) && !part.hasPrefix("-")
                  }), !["include_dir", "exclude_dir"].contains(name) || parts.count == 1 else {
                throw RouterFailure.message("Некорректный путь «\(value)». Используйте латинские буквы, цифры, дефис, точку и подчёркивание.")
            }
        }
        let dns = kvasDNSServer.split(separator: "#", omittingEmptySubsequences: false)
        let octets = dns.first?.split(separator: ".", omittingEmptySubsequences: false) ?? []
        guard Router.safeFilename(kvasIPSet), !kvasIPSet.hasPrefix("-"), kvasIPSet.utf8.count <= 31,
              dns.count == 2, octets.count == 4,
              octets.allSatisfy({ UInt8($0).map(String.init) == String($0) }),
              let port = UInt16(dns[1]), port > 0, String(port) == dns[1] else {
            throw RouterFailure.message("Проверьте имя ipset и DNS-сервер kvas в формате IPv4#порт.")
        }
        let files = [kvasList, kvasGenerated, kvasDNSConfig, kvasInit, dnsmasqInit, nfqwsInit, nfqwsDirectory]
            .map { etcDirectory + "/" + $0 } + [kvasUpdate, nfqwsPID]
        guard includeDirectory != excludeDirectory, Set(files).count == files.count,
              !files.contains(where: { file in files.contains { $0.hasPrefix(file + "/") } }) else {
            throw RouterFailure.message("Пути служб, их файлов и каталогов пересекаются.")
        }
    }

    func scriptParameters() throws -> String {
        try validate()
        let settings = (variables + [("kvas_set", kvasIPSet), ("dns_server", kvasDNSServer)]).map { "\($0.0)='\($0.1)'\n" }.joined()
        let digest = SHA256.hash(data: Data(settings.utf8)).map { String(format: "%02x", $0) }.joined()
        return settings + "layout_id='\(digest)'\n"
    }

    func discovered(from data: Data) throws -> RouterLayout {
        let invalid = RouterFailure.message("Роутер вернул неполные или некорректные результаты поиска служб.")
        guard data.count < 32768, data.last == 10, let text = String(data: data, encoding: .utf8) else { throw invalid }
        var result = self
        let paths: [String: WritableKeyPath<Self, String>] = [
            "kvas_init": \.kvasInit, "dns_init": \.dnsmasqInit, "nf_init": \.nfqwsInit,
            "kvas_list": \.kvasList, "derived": \.kvasGenerated, "extra": \.kvasDNSConfig, "nf_dir": \.nfqwsDirectory
        ]
        var seen = Set<String>()
        for line in text.split(separator: "\n") {
            let pair = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard pair.count == 2, seen.insert(String(pair[0])).inserted else { throw invalid }
            if let path = paths[String(pair[0])] {
                result[keyPath: path] = String(pair[1])
            } else {
                guard ["0", "1"].contains(pair[1]) else { throw invalid }
                switch pair[0] {
                case "kvas_enabled": result.kvasEnabled = pair[1] == "1"
                case "nf_enabled": result.nfqwsEnabled = pair[1] == "1"
                default: throw invalid
                }
            }
        }
        guard seen == Set(paths.keys).union(["kvas_enabled", "nf_enabled"]) else { throw invalid }
        try result.validate()
        return result
    }
}
