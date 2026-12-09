import CryptoKit
import Foundation

enum RuleTarget: String, CaseIterable, Sendable {
    case kvas, include, exclude

    func destination(group: String?) -> String {
        if self == .kvas { return "hosts.list" }
        let file = group.map { "routemenu-service-" + $0.replacingOccurrences(of: "!", with: "_") } ?? "routemenu-manual"
        return "nfqws/\(rawValue)/\(file)"
    }
}

enum RouterFailure: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let message): return message }
    }
}

// The installed Kvas generator escapes dots and emits :.*literal: without
// anchors. Match those literals anywhere in a hostname, independently of DNS
// suffix matching used by ordinary dnsmasq and nfqws entries.
private struct HostLiterals {
    private var links: [[UInt8: Int]] = [[:]]
    private var endings = Set<Int>()

    init(_ words: Set<String>) {
        for word in words {
            var node = 0
            for byte in word.utf8 {
                if let child = links[node][byte] { node = child }
                else {
                    let child = links.count
                    links[node][byte] = child
                    links.append([:])
                    node = child
                }
            }
            endings.insert(node)
        }
    }

    func matches(_ host: String) -> Bool {
        guard !endings.isEmpty else { return false }
        let bytes = host.utf8
        for start in bytes.indices {
            var node = 0
            for byte in bytes[start...] {
                guard let next = links[node][byte] else { break }
                if endings.contains(next) { return true }
                node = next
            }
        }
        return false
    }
}

private struct ListFile {
    let path: String
    let active: Bool
    let rules: Set<DomainRule>
    let target: RuleTarget
    let wildcards: HostLiterals
    private let ancestors: Set<String>
    private let fragments: [Substring]

    init(path: String, active: Bool, rules: Set<DomainRule>,
         target: RuleTarget = .kvas, literals: Set<String> = []) {
        self.target = target
        wildcards = HostLiterals(literals)
        // Binary search locates a literal inside any stored nfqws hostname
        // without scanning each filename's entire list for each catalog rule.
        fragments = target == .kvas ? [] : rules.flatMap { rule in
            rule.host.indices.map { rule.host[$0...] }
        }.sorted()
        self.path = path
        self.active = active
        self.rules = rules
        var names = Set<String>()
        for name in Set(rules.map(\.host)).union(literals) {
            var suffix = name[...]
            while !suffix.isEmpty {
                names.insert(String(suffix))
                guard let dot = suffix.firstIndex(of: ".") else { break }
                suffix = suffix[suffix.index(after: dot)...]
            }
        }
        ancestors = names
    }

    func covers(_ rule: DomainRule) -> Bool {
        if wildcards.matches(rule.host) || (rule.exact && rules.contains(rule)) { return true }
        var suffix = rule.host[...]
        while !suffix.isEmpty {
            if rules.contains(DomainRule(host: String(suffix), exact: false)) { return true }
            guard let dot = suffix.firstIndex(of: ".") else { break }
            suffix = suffix[suffix.index(after: dot)...]
        }
        return false
    }

    func overlaps(_ rule: DomainRule, addingWildcard: Bool) -> Bool {
        if covers(rule) || (!rule.exact && ancestors.contains(rule.host)) { return true }
        guard addingWildcard && !rule.exact else { return false }
        var low = 0, high = fragments.count
        while low < high {
            let mid = low + (high - low) / 2
            if fragments[mid] < rule.host[...] { low = mid + 1 } else { high = mid }
        }
        return low < fragments.count && fragments[low].hasPrefix(rule.host)
    }
}

// Browsing and deleting a row only need file digests and byte offsets. Build
// the expensive hostname fragments once, on demand, for catalog comparisons.
private final class FileMatchIndexes: @unchecked Sendable {
    private let lock = NSLock()
    private var builders: [() -> ListFile]
    private var indexed: [ListFile] = []

    init(_ builders: [() -> ListFile]) { self.builders = builders }

    func files() -> [ListFile] {
        lock.withLock {
            if !builders.isEmpty {
                indexed = builders.map { $0() }
                builders.removeAll()
            }
            return indexed
        }
    }
}

struct ActiveRule: Identifiable, Hashable, Sendable {
    let path: String
    let pattern: String
    let lineNumber: Int
    let roleDescription: String
    let autoLearned: Bool
    let canRemove: Bool
    fileprivate let bytes: Range<Int>
    // The Kvas generator retains case and whitespace before an inline comment.
    fileprivate let kvasSource: String?
    var id: String { "\(path):\(lineNumber)" }
}

struct ActiveList: Identifiable, Hashable, Sendable {
    let path: String
    let roleDescription: String
    let count: Int
    let canRemoveWhole: Bool
    var id: String { path }
}

struct RouterSnapshot {
    let activeLists: [ActiveList]
    let activeRules: [ActiveRule]
    let revision: String
    private let indexes: FileMatchIndexes
    private let hashes: [String: String]
    private var files: [ListFile] { indexes.files() }
    fileprivate func hash(for path: String) -> String { hashes[path] ?? "absent" }

    // main/dnsmasq skips any line containing a run of four IPv4-like groups,
    // including domains such as 192.0.2.1.example.org.
    private static let kvasIP = try! NSRegularExpression(pattern: #"[0-9]{1,3}(\.[0-9]{1,3}){3}"#)
    private static let readPadding = CharacterSet(charactersIn: " \t")

    private static func kvasSource(line: String, pattern: String) -> String? {
        let read = line.trimmingCharacters(in: readPadding)
        let token = read.prefix { $0 != "#" }
        guard token.hasPrefix(pattern) else { return nil }
        let suffix = token.dropFirst(pattern.count)
        guard suffix.utf8.allSatisfy({ [9, 13, 32].contains($0) }),
              kvasIP.firstMatch(in: pattern, range: NSRange(pattern.startIndex..., in: pattern)) == nil
        else { return nil }
        // Only this suffix can contain repeated spaces in a validated domain.
        return suffix.isEmpty ? pattern : pattern + suffix.replacingOccurrences(of: " +", with: " ", options: .regularExpression)
    }

    init(data: Data) throws {
        guard let text = String(data: data, encoding: .utf8) else {
            throw RouterFailure.message("Неверная кодировка ответа SSH.")
        }
        guard text.last == "\n" else { throw RouterFailure.message("Получен неполный снимок списков.") }
        var builders: [() -> ListFile] = []
        var hashes: [String: String] = [:]
        var entries: [ActiveRule] = []
        var lists: [ActiveList] = []
        let configured = text.hasPrefix("layout\t")
        if configured {
            guard text.hasSuffix("\nend\n") else { throw RouterFailure.message("Получен неполный снимок списков.") }
        }
        var manifestSeen = false
        let rows = text.split(separator: "\n")
        for (index, row) in rows.enumerated() {
            if configured && index == rows.count - 1 { break }
            let parts = row.split(separator: "\t", omittingEmptySubsequences: false)
            if configured && index == 0 {
                guard parts.count == 2, parts[1].utf8.count == 64,
                      parts[1].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                    throw RouterFailure.message("Некорректная подпись настроек роутера.")
                }
                continue
            }
            if parts.first == "profiles" {
                guard !manifestSeen, parts.count == 2, parts[1].utf8.count == 64,
                      parts[1].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                    throw RouterFailure.message("Некорректная подпись профилей nfqws.")
                }
                manifestSeen = true
                continue
            }
            guard parts.count == 3, ["0", "1", "i", "e", "b", "a", "x"].contains(parts[0]) else {
                throw RouterFailure.message("Неизвестный формат снимка списков. Перезапустите RouteMenu.")
            }
            let path = String(parts[1])
            let known = ["hosts.list", "nfqws/user.list", "nfqws/auto.list", "nfqws/exclude.list"]
            let fields = path.split(separator: "/", omittingEmptySubsequences: false)
            let group = fields.count == 3 && fields[0] == "nfqws" &&
                ["include", "exclude"].contains(fields[1]) && Router.safeFilename(String(fields[2]))
            let flat = fields.count == 2 && fields[0] == "nfqws" && fields[1].hasSuffix(".list") && Router.safeFilename(String(fields[1]))
            guard (known.contains(path) || group || flat), hashes[path] == nil else {
                throw RouterFailure.message("Некорректный путь в снимке списков.")
            }
            guard let bytes = Data(base64Encoded: String(parts[2])) else {
                throw RouterFailure.message("Повреждены данные base64 для \(path).")
            }
            guard String(data: bytes, encoding: .utf8) != nil else {
                throw RouterFailure.message("Кодировка файла \(path) отличается от UTF-8.")
            }
            let active = parts[0] != "0"
            let kvas = path == "hosts.list"
            let auto = parts[0] == "a" || parts[0] == "x"
            let both = parts[0] == "b" || parts[0] == "x"
            let role: RuleTarget
            switch parts[0] {
            case "i", "a", "b", "x": role = .include
            case "e": role = .exclude
            default: role = kvas ? .kvas : path.hasPrefix("nfqws/exclude") ? .exclude : .include
            }
            let roleDescription = kvas ? "kvas" : both ? "nfqws · включение и исключение" :
                role == .include ? "nfqws · включение" : "nfqws · исключение"
            let firstEntry = entries.count
            var literals = Set<String>()
            let rows = bytes.split(separator: 10, omittingEmptySubsequences: false)
            let rules = rows.enumerated().compactMap { index, row -> DomainRule? in
                let line = String(decoding: row, as: UTF8.self)
                let pattern = (kvas ? String(line.prefix { $0 != "#" }) : line)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let item = pattern.lowercased()
                guard !item.isEmpty, !item.hasPrefix("#") else { return nil }
                let marked = item.hasPrefix(kvas ? "*" : "^")
                var name = marked ? String(item.dropFirst()) : item
                if kvas && marked && name.hasPrefix(".") { name.removeFirst() }
                let validDomain = Router.validHost(name)
                if active {
                    // Include the original line ending, including CRLF. A final
                    // unterminated line ends exactly at the end of the file.
                    let end = row.endIndex < bytes.endIndex ? row.endIndex + 1 : row.endIndex
                    let numeric = name.split(separator: ".").last?.allSatisfy(\.isNumber) == true
                    let domain = validDomain && !numeric && pattern.utf8.allSatisfy { $0 < 128 }
                    let source = kvas && domain ? Self.kvasSource(line: line, pattern: pattern) : nil
                    entries.append(ActiveRule(path: path, pattern: pattern, lineNumber: index + 1,
                        roleDescription: roleDescription, autoLearned: auto, canRemove: kvas ? source != nil : domain,
                        bytes: row.startIndex..<end, kvasSource: source))
                }
                guard validDomain else { return nil }
                if kvas && marked {
                    literals.insert(String(item.dropFirst()))
                    return nil
                }
                return DomainRule(host: name, exact: !kvas && marked)
            }
            if active {
                lists.append(ActiveList(path: path, roleDescription: roleDescription,
                    count: entries.count - firstEntry, canRemoveWhole: group))
            }
            hashes[path] = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            builders.append {
                ListFile(path: path, active: active, rules: Set(rules), target: role, literals: literals)
            }
            if both {
                builders.append { ListFile(path: path, active: true, rules: Set(rules), target: .exclude) }
            }
        }
        guard configured ? manifestSeen : Set(hashes.keys).isSuperset(of: ["hosts.list", "nfqws/user.list", "nfqws/auto.list", "nfqws/exclude.list"]) else {
            throw RouterFailure.message("В снимке отсутствуют обязательные списки.")
        }
        activeLists = lists
        activeRules = entries
        self.hashes = hashes
        indexes = FileMatchIndexes(builders)
        revision = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func willRestart(target: RuleTarget, group: String?) -> Bool {
        let destination = target.destination(group: group)
        return target != .kvas && !files.contains { $0.active && $0.path == destination && $0.target == target }
    }

    func hits(_ host: String, layout: RouterLayout? = nil) -> [String] {
        let rule = DomainRule(host: host.lowercased(), exact: true)
        return files.filter { $0.covers(rule) }.map { file in
            let label: String
            switch file.target {
            case .kvas: label = "kvas"
            case .exclude: label = "Исключение nfqws"
            case .include: label = "Включение nfqws"
            }
            return "\(label) · \(layout?.displayPath(file.path) ?? file.path)" + (file.active ? "" : " (файл не подключён)")
        }
    }

    func unsupported(_ rules: [DomainRule], target: RuleTarget) -> [DomainRule] {
        guard target == .kvas else { return [] }
        // This router generates dnsmasq /domain/ directives for plain hosts.
        // A standalone exact match cannot be promised by that backend.
        let existing = files.first { $0.target == .kvas }
        let coverage = ListFile(path: "hosts.list", active: true, rules: Set(rules.filter { !$0.exact }))
        return rules.filter { $0.exact && existing?.covers($0) != true && !coverage.covers($0) }
    }

    func additions(_ rules: [DomainRule], target: RuleTarget, group: String?) -> [DomainRule] {
        let destination = target.destination(group: group)
        let current = files.first { $0.path == destination }
        var seen = Set<DomainRule>()
        return rules.filter { rule in
            Router.validHost(rule.host) && (target != .kvas || !rule.exact) &&
                (target == .kvas ? current?.wildcards.matches(rule.host) : current?.covers(rule)) != true && seen.insert(rule).inserted
        }
    }

    func conflicts(_ rules: [DomainRule], target: RuleTarget, layout: RouterLayout? = nil) -> [String] {
        let others = files.filter { $0.active && $0.target != target }
        return others.compactMap { file in
            let overlap = rules.filter { file.overlaps($0, addingWildcard: target == .kvas) }
            guard let first = overlap.first else { return nil }
            let detail = "\(layout?.displayPath(file.path) ?? file.path) · \(overlap.count) (\(first.host))"
            if file.target == .exclude && target == .include {
                return "Исключения nfqws имеют приоритет: " + detail
            }
            if file.target == .include && target == .exclude {
                return "Исключение перекроет включения nfqws: " + detail
            }
            return "Пересечение правил: " + detail
        }
    }
}

struct Router: Sendable {
    let ssh: SSHClient

    var layout = RouterLayout()

    static func safeFilename(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && name.utf8.count <= 255 &&
            name.utf8.allSatisfy { asciiAlphanumeric($0) || [45, 46, 95].contains($0) }
    }

    private static func asciiAlphanumeric(_ byte: UInt8) -> Bool {
        (97...122).contains(byte) || (65...90).contains(byte) || (48...57).contains(byte)
    }

    fileprivate static func validHost(_ name: String) -> Bool {
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        return name.utf8.count <= 253 && labels.count > 1 &&
            labels.allSatisfy { label in
                (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-" &&
                    label.utf8.allSatisfy { asciiAlphanumeric($0) || $0 == 45 || $0 == 95 }
            }
    }

    private static let scripts = Result { () throws -> [String: String] in
        let packaged = Bundle.main.url(forResource: "RouteMenu_RouteMenu", withExtension: "bundle").flatMap(Bundle.init(url:))
        let bundle = packaged ?? Bundle.module
        let folder = bundle.bundleURL
        func inode() throws -> UInt64? {
            let attributes = try FileManager.default.attributesOfItem(atPath: folder.path)
            return (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
        }
        let original = try inode()
        var result: [String: String] = [:]
        for name in ["snapshot", "apply", "health", "restart-service", "dns-instances", "discover", "layout-paths"] {
            guard let url = bundle.url(forResource: name, withExtension: "sh", subdirectory: "Resources") else {
                throw RouterFailure.message("В приложении отсутствует скрипт \(name).")
            }
            result[name] = try String(contentsOf: url, encoding: .utf8)
        }
        guard let original, try inode() == original else {
            throw RouterFailure.message("RouteMenu обновился при загрузке. Перезапустите приложение.")
        }
        return result
    }

    static func prepareResources() throws { _ = try scripts.get() }

    static func resource(_ name: String, layout: RouterLayout = .init()) throws -> String {
        let resources = try scripts.get()
        guard let script = resources[name] else { throw RouterFailure.message("Неизвестный скрипт RouteMenu.") }
        if name == "apply" || name == "restart-service", let shared = resources["dns-instances"] {
            return shared + "\n" + script
        }
        if ["snapshot", "health", "discover"].contains(name), let paths = resources["layout-paths"] {
            return try layout.scriptParameters() + paths + script
        }
        return script
    }

    func discoverLayout() async throws -> RouterLayout {
        let script = try Self.resource("discover", layout: layout)
        return try await layout.discovered(from: ssh.run("sh -s", input: Data(script.utf8)))
    }

    func readRuleData() async throws -> Data {
        let script = try Self.resource("snapshot", layout: layout) + "\nsnapshot_when_idle\n"
        return try await ssh.run("sh -s", input: Data(script.utf8))
    }

    static func applyScript(_ rules: [DomainRule], target: RuleTarget, group: String?, snapshot: RouterSnapshot, layout: RouterLayout = .init()) throws -> String? {
        if let group {
            guard (1...128).contains(group.utf8.count), group.utf8.allSatisfy({
                (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 33
            }) else {
                throw RouterFailure.message("Недопустимое имя группы.")
            }
        }
        guard rules.allSatisfy({ validHost($0.host) && $0.host == $0.host.lowercased() }) else {
            throw RouterFailure.message("Некорректное имя домена в предпросмотре.")
        }
        let additions = snapshot.additions(rules, target: target, group: group)
        guard !additions.isEmpty else { return nil }
        let lines = additions.map { rule in
            (target == .kvas ? "*" : rule.exact ? "^" : "") + rule.host
        }.joined(separator: "\n")
        let destination = target.destination(group: group)
        // All interpolated values are validated ASCII identifiers, hashes or domain rules.
        let parameters = "\nexpected='\(snapshot.revision)'\nexpected_file='\(snapshot.hash(for: destination))'\ndestination='\(destination)'\nrules='\(lines)'\n"
        return try resource("snapshot", layout: layout) + parameters + resource("apply")
    }

    func apply(_ rules: [DomainRule], target: RuleTarget, group: String?, snapshot: RouterSnapshot) async throws {
        guard let script = try Self.applyScript(rules, target: target, group: group, snapshot: snapshot, layout: layout) else { return }
        try await transact(script)
    }

    static func removeScript(_ rule: ActiveRule, snapshot: RouterSnapshot, layout: RouterLayout = .init()) throws -> String {
        guard rule.canRemove, snapshot.activeRules.contains(rule) else {
            throw RouterFailure.message("Выберите действующее доменное правило из свежего списка.")
        }
        let source = rule.kvasSource ?? ""
        let dnsPattern = source.hasPrefix("*") ?
            ":.*" + source.dropFirst().replacingOccurrences(of: ".", with: "\\.") + ":" : source
        let last = rule.kvasSource != nil && !snapshot.activeRules.contains {
            $0.lineNumber != rule.lineNumber && $0.kvasSource == source
        }
        // Only validated domain syntax, a snapshot-validated path, digests and
        // byte bounds enter the shell. Raw lines (including comments) do not.
        let parameters = """

        operation=remove
        expected='\(snapshot.revision)'
        expected_file='\(snapshot.hash(for: rule.path))'
        destination='\(rule.path)'
        remove_start=\(rule.bytes.lowerBound)
        tail_from=\(rule.bytes.upperBound + 1)
        last_copy=\(last ? 1 : 0)
        removed_ipset='ipset=/\(dnsPattern)/\(layout.kvasIPSet)'
        removed_server='server=/\(dnsPattern)/\(layout.kvasDNSServer)'

        """
        return try resource("snapshot", layout: layout) + parameters + resource("apply")
    }

    static func removeListScript(_ path: String, snapshot: RouterSnapshot, layout: RouterLayout = .init()) throws -> String {
        guard snapshot.activeLists.contains(where: { $0.path == path && $0.canRemoveWhole }) else {
            throw RouterFailure.message("Выберите подключённый файл группы nfqws.")
        }
        let parameters = """

        operation=remove_list
        expected='\(snapshot.revision)'
        expected_file='\(snapshot.hash(for: path))'
        destination='\(path)'

        """
        return try resource("snapshot", layout: layout) + parameters + resource("apply")
    }

    func removeList(_ path: String, snapshot: RouterSnapshot) async throws {
        try await transact(Self.removeListScript(path, snapshot: snapshot, layout: layout))
    }

    func remove(_ rule: ActiveRule, snapshot: RouterSnapshot) async throws {
        try await transact(Self.removeScript(rule, snapshot: snapshot, layout: layout))
    }

    private func transact(_ script: String) async throws {
        let result = try await ssh.run("sh -s", input: Data(script.utf8))
        guard String(decoding: result, as: UTF8.self).split(separator: "\n").last == "OK" else {
            throw RouterFailure.message("Подтверждение применения не получено. Обновите списки перед следующей попыткой.")
        }
    }
}
