import Combine
import Foundation

enum RuleSource: String, CaseIterable {
    case all = "Все источники", kvas = "kvas", nfqws = "nfqws"

    func includes(_ path: String) -> Bool {
        self == .all || (path == "hosts.list" ? self == .kvas : self == .nfqws)
    }
}

extension ActiveList {
    var name: String { path == "hosts.list" ? "Список kvas" : (path as NSString).lastPathComponent }
}

struct RulePageRequest: Hashable {
    let revision: String
    let query: String
    let source: RuleSource
    let path: String?
    let number: Int

    var listsSources: Bool { path == nil && query.isEmpty }
}

struct RulePage {
    static let size = 30
    let request: RulePageRequest
    let sources: [ActiveList]
    let rules: [ActiveRule]
    let total: Int
    let number: Int
    var pageCount: Int { max(1, (total + Self.size - 1) / Self.size) }

    // Work on the generic executor. Only the current page is published to SwiftUI.
    static func find(_ snapshot: RouterSnapshot, for request: RulePageRequest, layout: RouterLayout = .init()) async throws -> Self {
        let all = snapshot.activeRules
        let groups = request.listsSources ? snapshot.activeLists.filter { request.source.includes($0.path) } : []
        let matchingPaths = Set(snapshot.activeLists.compactMap { file in
            request.path == nil && layout.displayPath(file.path).lowercased().contains(request.query) ? file.path : nil
        })
        var hits: [Int] = []
        var exact: [Int] = []
        if !request.listsSources {
            for (i, rule) in all.enumerated() {
                if i.isMultiple(of: 256) { try Task.checkCancellation() }
                guard request.source.includes(rule.path), request.path == nil || rule.path == request.path else { continue }
                if request.query.isEmpty { hits.append(i); continue }
                let pattern = rule.pattern.lowercased()
                if pattern == request.query || pattern.drop(while: { "*^.".contains($0) }) == request.query {
                    exact.append(i)
                } else if pattern.contains(request.query) || matchingPaths.contains(rule.path) {
                    hits.append(i)
                }
            }
        }
        let total = request.listsSources ? groups.count : exact.count + hits.count
        let number = min(max(0, request.number), max(0, total - 1) / size)
        let offset = number * size
        let displayed: [Int]
        if offset < exact.count {
            let priority = exact.dropFirst(offset).prefix(size)
            displayed = Array(priority) + hits.prefix(size - priority.count)
        } else {
            displayed = Array(hits.dropFirst(offset - exact.count).prefix(size))
        }
        return Self(request: request, sources: Array(groups.dropFirst(offset).prefix(size)),
                    rules: displayed.map { all[$0] }, total: total, number: number)
    }
}

@MainActor final class RuleBrowser: ObservableObject {
    @Published var query = "" { didSet { if query != oldValue { page = 0 } } }
    @Published var source: RuleSource = .all {
        didSet { if source != oldValue { path = nil; page = 0 } }
    }
    @Published private(set) var path: String?
    private var returnQuery = ""
    private var returnPage = 0
    var backTitle: String { returnQuery.isEmpty ? "Списки" : "К поиску" }
    @Published var page = 0
    @Published private(set) var result: RulePage?

    func open(_ file: String?) {
        if let file {
            if path == nil { returnQuery = query; returnPage = page }
            path = file
            query = ""
            page = 0
        } else {
            path = nil
            query = returnQuery
            page = returnPage
        }
    }

    func request(_ revision: String) -> RulePageRequest {
        RulePageRequest(revision: revision, query: query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                        source: source, path: path, number: page)
    }

    func load(_ snapshot: RouterSnapshot, for request: RulePageRequest, layout: RouterLayout = .init()) async {
        if result?.request == request { return }
        do {
            if !request.query.isEmpty { try await Task.sleep(nanoseconds: 120_000_000) }
            let found = try await RulePage.find(snapshot, for: request, layout: layout)
            try Task.checkCancellation()
            result = found
        } catch { /* A newer query or another view superseded this page. */ }
    }
}
