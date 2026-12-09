import CryptoKit
import Foundation

struct DomainRule: Hashable, Sendable {
    let host: String
    let exact: Bool
}

struct ServiceMatch: Identifiable, Sendable {
    let id: String
    let rules: [DomainRule]
    let warnings: [String]
}

struct CatalogResult: Sendable {
    let matches: [ServiceMatch]
    let notice: String?
}

private let maximumCatalogSize = 32 * 1024 * 1024

private enum CatalogError: LocalizedError {
    case malformed, http, checksum, unavailable

    var errorDescription: String? {
        switch self {
        case .malformed: return "Не удалось прочитать формат каталога v2fly."
        case .http: return "GitHub не вернул файл каталога v2fly."
        case .checksum: return "Контрольная сумма каталога v2fly не совпала."
        case .unavailable: return "Каталог v2fly недоступен, локальной копии для поиска нет."
        }
    }
}

// Reads the length-delimited messages in v2ray's routercommon/common.proto.
// All ranges refer to one buffer, including nested messages.
private struct WireReader {
    let bytes: [UInt8]
    var cursor: Int
    let end: Int

    mutating func varint() throws -> UInt64 {
        var result: UInt64 = 0
        for shift in stride(from: 0, through: 63, by: 7) {
            guard cursor < end else { throw CatalogError.malformed }
            let byte = bytes[cursor]
            cursor += 1
            if shift == 63 && byte > 1 { throw CatalogError.malformed }
            result |= UInt64(byte & 127) << shift
            if byte < 128 { return result }
        }
        throw CatalogError.malformed
    }

    mutating func range(_ length: Int) throws -> Range<Int> {
        guard length >= 0, length <= end - cursor else { throw CatalogError.malformed }
        defer { cursor += length }
        return cursor..<(cursor + length)
    }

    mutating func message() throws -> WireReader {
        guard let length = Int(exactly: try varint()) else { throw CatalogError.malformed }
        let bounds = try range(length)
        return WireReader(bytes: bytes, cursor: bounds.lowerBound, end: bounds.upperBound)
    }

    mutating func string() throws -> String {
        let value = try message()
        guard let text = String(bytes: bytes[value.cursor..<value.end], encoding: .utf8) else {
            throw CatalogError.malformed
        }
        return text
    }

    mutating func skip(_ tag: UInt64) throws {
        guard tag >> 3 > 0 else { throw CatalogError.malformed }
        switch tag & 7 {
        case 0: _ = try varint()
        case 1: _ = try range(8)
        case 2: _ = try message()
        case 5: _ = try range(4)
        default: throw CatalogError.malformed
        }
    }
}

private func catalogHostIsValid(_ host: String) -> Bool {
    guard !host.isEmpty, host.utf8.count <= 253 else { return false }
    return host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
        (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
            && label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }
}

struct CatalogIndex: Sendable {
    private var services: [String: ServiceMatch] = [:]
    private var reverse: [DomainRule: [String]] = [:]
    private enum Record {
        case domain(DomainRule), singleLabel, unsupported
    }

    private var hasSkipped = false

    init(data: Data) throws {
        guard !data.isEmpty, data.count <= maximumCatalogSize else { throw CatalogError.malformed }
        let bytes = [UInt8](data)
        var root = WireReader(bytes: bytes, cursor: 0, end: bytes.count)
        while root.cursor < root.end {
            let tag = try root.varint()
            guard tag == 10 else { try root.skip(tag); continue }
            var site = try root.message()
            var id = ""
            var rules: Set<DomainRule> = []
            var unsupported = 0
            var singleLabel = 0
            while site.cursor < site.end {
                let field = try site.varint()
                switch field {
                case 10:
                    id = try site.string().lowercased()
                case 18:
                    switch try Self.readRule(site.message()) {
                    case let .domain(rule): rules.insert(rule)
                    case .singleLabel: singleLabel += 1
                    case .unsupported: unsupported += 1
                    }
                default:
                    try site.skip(field)
                }
            }
            guard !id.isEmpty, id.utf8.count <= 128, id.utf8.allSatisfy({
                (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 33
            }), services[id] == nil else { throw CatalogError.malformed }
            let ordered = rules.sorted { a, b in a.host == b.host ? !a.exact && b.exact : a.host < b.host }
            var warnings = unsupported == 0 ? [] : ["Пропущено правил с неподдерживаемым типом или именем: \(unsupported)."]
            if singleLabel > 0 {
                warnings.append("Пропущено одноуровневых имён (включая домены верхнего уровня): \(singleLabel).")
            }
            services[id] = ServiceMatch(id: id, rules: ordered, warnings: warnings)
            for rule in ordered { reverse[rule, default: []].append(id) }
            if !warnings.isEmpty { hasSkipped = true }
        }
        guard !services.isEmpty, !reverse.isEmpty else { throw CatalogError.malformed }
    }

    private static func readRule(_ input: WireReader) throws -> Record {
        var reader = input
        var kind: UInt64 = 0
        var value = ""
        while reader.cursor < reader.end {
            let tag = try reader.varint()
            switch tag {
            case 8: kind = try reader.varint()
            case 18: value = try reader.string().lowercased()
            default: try reader.skip(tag)
            }
        }
        guard !value.isEmpty else { throw CatalogError.malformed }
        guard kind == 2 || kind == 3, catalogHostIsValid(value) else { return .unsupported }
        guard value.contains(".") else { return .singleLabel }
        return .domain(DomainRule(host: value, exact: kind == 3))
    }

    func search(_ query: String, notice: String? = nil) -> CatalogResult {
        let host = query.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        var specificity: [String: Int] = [:]
        func collect(_ rule: DomainRule, score: Int) {
            for id in reverse[rule] ?? [] { specificity[id] = max(specificity[id] ?? 0, score) }
        }
        collect(DomainRule(host: host, exact: true), score: 2 * host.utf8.count + 1)
        var suffix = host[...]
        while !suffix.isEmpty {
            collect(DomainRule(host: String(suffix), exact: false), score: 2 * suffix.utf8.count)
            guard let dot = suffix.firstIndex(of: ".") else { break }
            suffix = suffix.suffix(from: suffix.index(after: dot))
        }
        let matches = specificity.keys.compactMap { services[$0] }.sorted { lhs, rhs in
            // Prefer a specific service to a country or a category containing it.
            let priority: (ServiceMatch) -> Int = { service in
                let id = service.id
                return id.hasPrefix("category-") || id.hasPrefix("geolocation-") || id == "cn" ? 1 : 0
            }
            let a = (priority(lhs), -(specificity[lhs.id] ?? 0), lhs.rules.count, lhs.id)
            let b = (priority(rhs), -(specificity[rhs.id] ?? 0), rhs.rules.count, rhs.id)
            return a < b
        }
        var notes = [notice].compactMap { $0 }
        if matches.isEmpty && hasSkipped {
            notes.append("Поиск выполнен по применимым доменным правилам. Шаблоны keyword, regexp и одноуровневые имена пропущены.")
        }
        return CatalogResult(matches: matches, notice: notes.isEmpty ? nil : notes.joined(separator: "\n"))
    }
}

actor DomainCatalog {
    private struct Snapshot: Sendable {
        let index: CatalogIndex
        let retryAfter: Date
        let notice: String?
    }

    private let cacheURL: URL
    private let download: @Sendable () async throws -> Data
    private var snapshot: Snapshot?
    private var pending: Task<Snapshot, Error>?
    private static let lifetime: TimeInterval = 86_400

    init(cacheURL: URL? = nil, download: @escaping @Sendable () async throws -> Data = { try await DomainCatalog.fetch() }) {
        self.cacheURL = cacheURL ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RouteMenu/dlc.dat")
        self.download = download
    }

    func lookup(_ host: String) async throws -> CatalogResult {
        if let snapshot, snapshot.retryAfter > Date() { return snapshot.index.search(host, notice: snapshot.notice) }
        if let pending {
            let loaded = try await pending.value
            return loaded.index.search(host, notice: loaded.notice)
        }
        let task = Task { try await self.load() }
        pending = task
        defer { pending = nil }
        let loaded = try await task.value
        snapshot = loaded
        return loaded.index.search(host, notice: loaded.notice)
    }

    private func load() async throws -> Snapshot {
        let attributes = try? FileManager.default.attributesOfItem(atPath: cacheURL.path)
        let stamp = attributes?[.modificationDate] as? Date
        func fromCache() throws -> CatalogIndex {
            guard let size = attributes?[.size] as? NSNumber, size.int64Value <= maximumCatalogSize else {
                throw CatalogError.malformed
            }
            return try CatalogIndex(data: Data(contentsOf: cacheURL, options: .mappedIfSafe))
        }
        if let stamp, (0..<Self.lifetime).contains(-stamp.timeIntervalSinceNow), let index = try? fromCache() {
            return Snapshot(index: index, retryAfter: stamp.addingTimeInterval(Self.lifetime), notice: nil)
        }
        do {
            let data = try await download()
            let index = try CatalogIndex(data: data)
            var notice: String?
            do {
                try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: cacheURL, options: .atomic)
            } catch {
                notice = "Каталог загружен. Не удалось сохранить локальную копию."
            }
            return Snapshot(index: index, retryAfter: Date().addingTimeInterval(Self.lifetime), notice: notice)
        } catch {
            if let index = snapshot?.index ?? (try? fromCache()) {
                let date = stamp.map { " от " + $0.formatted(date: .numeric, time: .shortened) } ?? ""
                return Snapshot(index: index, retryAfter: Date().addingTimeInterval(300),
                                notice: "GitHub не удалось обновить. Используется сохранённый каталог\(date).")
            }
            if error is CatalogError { throw error }
            throw CatalogError.unavailable
        }
    }

    // This is the upstream compiler's release of data/, including filtered
    // inclusions and affiliations. The app never needs a local git installation.
    static func fetch() async throws -> Data {
        let base = URL(string: "https://github.com/v2fly/domain-list-community/releases/latest/download/")!
        @Sendable func get(_ name: String, maxSize: Int) async throws -> Data {
            var request = URLRequest(url: base.appendingPathComponent(name))
            request.timeoutInterval = 25
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  response.expectedContentLength <= maxSize else { throw CatalogError.http }
            var data = Data()
            if response.expectedContentLength > 0 { data.reserveCapacity(Int(response.expectedContentLength)) }
            for try await byte in bytes {
                guard data.count < maxSize else { throw CatalogError.http }
                data.append(byte)
            }
            guard !data.isEmpty else { throw CatalogError.http }
            return data
        }
        async let catalog = get("dlc.dat", maxSize: maximumCatalogSize)
        async let checksum = get("dlc.dat.sha256sum", maxSize: 512)
        let (data, digest) = try await (catalog, checksum)
        let expected = String(decoding: digest, as: UTF8.self).split(whereSeparator: \.isWhitespace).first
        let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard let expected, expected == actual else { throw CatalogError.checksum }
        return data
    }
}
