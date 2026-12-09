import Foundation
import SwiftUI

enum SiteInput {
    static func host(_ input: String) throws -> String {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains("\\"), text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let url = URL(string: text.contains("://") ? text : "https://" + text),
              ["http", "https"].contains(url.scheme?.lowercased()), url.user == nil, url.password == nil,
              var host = url.host?.lowercased() else {
            throw RouteError("Введите доменное имя или ссылку HTTP/HTTPS без данных для входа.")
        }
        if host.hasSuffix(".") { host.removeLast() }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count > 1, host.utf8.count <= 253,
              labels.last?.contains(where: { !$0.isNumber }) == true,
              labels.allSatisfy({ s in
                  (1...63).contains(s.utf8.count) && s.first != "-" && s.last != "-" &&
                  s.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
              }) else { throw RouteError("Нужно полное доменное имя, например open.spotify.com.") }
        return host
    }
}

extension RuleTarget {
    var title: String {
        switch self {
        case .kvas: return "kvas"
        case .include: return "nfqws · включить"
        case .exclude: return "nfqws · исключить"
        }
    }
}

struct RulePreview {
    let rules: [DomainRule]
    let additions: [DomainRule]
    let skipped: [DomainRule]
    let warnings: [String]
    let widened: Int
    let willRestart: Bool
    let extraHosts: Int

    init(host: String, service: ServiceMatch?, target: RuleTarget, wildcard: Bool, snapshot: RouterSnapshot, layout: RouterLayout? = nil) {
        let originals = service?.rules ?? [DomainRule(host: host, exact: true)]
        let widen = target == .kvas && wildcard
        var seen = Set<DomainRule>()
        rules = originals.map { widen ? DomainRule(host: $0.host, exact: false) : $0 }.filter { seen.insert($0).inserted }
        widened = widen ? originals.filter(\.exact).count : 0
        // Count other domain names literally listed in this service. The URL
        // host can itself be covered by a parent rule rather than listed.
        extraHosts = Set(originals.map(\.host)).subtracting([host]).count
        additions = snapshot.additions(rules, target: target, group: service?.id)
        willRestart = !additions.isEmpty && snapshot.willRestart(target: target, group: service?.id)
        skipped = snapshot.unsupported(rules, target: target)
        warnings = (service?.warnings ?? []) + snapshot.conflicts(rules, target: target, layout: layout)
    }
}

private actor PreviewBuilder {
    func hits(_ host: String, in snapshot: RouterSnapshot, layout: RouterLayout) -> [String] { snapshot.hits(host, layout: layout) }

    func build(host: String, service: ServiceMatch, target: RuleTarget, wildcard: Bool, snapshot: RouterSnapshot, layout: RouterLayout) -> RulePreview? {
        guard !Task.isCancelled else { return nil }
        return RulePreview(host: host, service: service, target: target, wildcard: wildcard, snapshot: snapshot, layout: layout)
    }
}

protocol RuleManagement {
    func readRuleData() async throws -> Data
    func apply(_ rules: [DomainRule], target: RuleTarget, group: String?, snapshot: RouterSnapshot) async throws
    func remove(_ rule: ActiveRule, snapshot: RouterSnapshot) async throws
    func removeList(_ path: String, snapshot: RouterSnapshot) async throws
}

protocol RouterMonitoring: Sendable {
    func readHealth() async throws -> RouterHealth
    func restart(_ service: RouterService) async throws
}

extension Router: RuleManagement, RouterMonitoring {}

enum PanelSection: String, CaseIterable {
    case add = "Главная", rules = "Правила"
}

enum RemovalSelection: Equatable {
    case rule(ActiveRule)
    case list(ActiveList)
}

@MainActor final class Workflow: ObservableObject {
    enum Step { case input, existing, results, saved }
    @Published private(set) var section: PanelSection = .add
    @Published private var savedSnapshot: SavedRouterSnapshot?
    var ruleSnapshot: RouterSnapshot? { savedSnapshot?.value }
    var rulesReadAt: Date? { savedSnapshot?.readAt }
    var showsPreviousRules: Bool { savedSnapshot?.predatesMutation == true }
    @Published private(set) var rulesReadOnly = false
    @Published private(set) var removal: RemovalSelection?
    var selectedRule: ActiveRule? {
        if case .rule(let row) = removal { return row }
        return nil
    }
    @Published private(set) var rulesError: String?
    @Published private(set) var rulesStatus: String?
    @Published var expanded = false
    @Published var input = "" {
        didSet { if oldValue != input { resetResult() } }
    }
    @Published private(set) var step: Step = .input
    @Published private(set) var busy: String?
    @Published private(set) var online = false
    @Published private(set) var host = ""
    @Published private(set) var hits: [String] = []
    @Published private(set) var matches: [ServiceMatch] = []
    @Published private(set) var notice: String?
    @Published private(set) var error: String?
    @Published private(set) var saved = ""
    @Published private(set) var catalogFailed = false
    @Published var serviceID = "" { didSet { updatePreview() } }
    @Published var target: RuleTarget = .kvas { didSet { updatePreview() } }
    @Published var wildcard = true { didSet { updatePreview() } }
    @Published private(set) var preview: RulePreview?
    private var snapshot: RouterSnapshot?
    private let previewBuilder = PreviewBuilder()
    private var previewTask: Task<Void, Never>?
    private let catalog = DomainCatalog()
    @Published private(set) var profile: RouterProfile
    @Published var showsSettings = false
    private var ssh: SSHClient
    private var management: any RuleManagement

    @Published private(set) var health: RouterHealth?
    @Published private(set) var measuredAt: Date?
    @Published private(set) var healthError: String?
    @Published private(set) var restartMessage: String?
    @Published var restartConfirmation: RouterService?
    @Published private(set) var restarting: RouterService?
    private var healthGeneration = 0
    private var readingHealth = false
    private var lastHealthAttempt: Date?
    private var monitoring: any RouterMonitoring
    private var cache: RouterSnapshotCache

    init(profile: RouterProfile = RouterProfile(), management: (any RuleManagement)? = nil,
         cache: RouterSnapshotCache = RouterSnapshotCache(), monitoring: (any RouterMonitoring)? = nil) {
        self.cache = cache
        self.profile = profile
        ssh = SSHClient(endpoint: profile.endpoint)
        let router = Router(ssh: ssh, layout: profile.layout)
        target = profile.layout.kvasEnabled ? .kvas : .include
        self.monitoring = monitoring ?? router
        self.management = management ?? router
    }

    static func application() -> Workflow {
        do {
            let profile = try RouterProfile.load()
            return try Workflow(profile: profile, cache: profile.snapshotCache())
        } catch {
            let model = Workflow()
            model.error = "Не удалось загрузить настройки роутера. " + error.localizedDescription
            return model
        }
    }

    var targets: [RuleTarget] {
        RuleTarget.allCases.filter { $0 == .kvas ? profile.layout.kvasEnabled : profile.layout.nfqwsEnabled }
    }

    func displayPath(_ path: String) -> String { profile.layout.displayPath(path) }

    func discover(_ draft: RouterProfile) async throws -> RouterLayout {
        try draft.endpoint.validate()
        let client = draft.endpoint == profile.endpoint ? ssh : SSHClient(endpoint: draft.endpoint)
        try await client.connect()
        return try await Router(ssh: client, layout: draft.layout).discoverLayout()
    }

    func configure(_ newProfile: RouterProfile, defaults: UserDefaults = .standard) throws {
        guard busy == nil else { throw RouteError("Дождитесь завершения операции.") }
        let newCache = try newProfile.snapshotCache()
        try newProfile.save(to: defaults)
        let client = SSHClient(endpoint: newProfile.endpoint)
        let router = Router(ssh: client, layout: newProfile.layout)
        ssh = client
        management = router
        monitoring = router
        cache = newCache
        profile = newProfile
        online = false
        invalidateHealth()
        restartMessage = nil
        restartConfirmation = nil
        resetResult()
        savedSnapshot = nil
        removal = nil
        rulesStatus = nil
        rulesError = nil
        rulesReadOnly = true
        target = targets.first ?? .kvas
        showsSettings = false
    }

    func start() async {
        guard busy == nil else { return }
        guard !profile.endpoint.host.isEmpty else { showsSettings = true; return }
        busy = "Открытие RouteMenu…"
        if let saved = try? await cache.offline() {
            savedSnapshot = saved
            online = await ssh.reuseExisting()
            rulesReadOnly = !online || saved.predatesMutation
            busy = nil
        } else {
            busy = nil
            await connect()
        }
    }

    private func invalidateHealth() {
        healthGeneration += 1
        health = nil
        measuredAt = nil
        healthError = nil
        lastHealthAttempt = nil
    }

    func refreshHealthIfNeeded() async {
        guard online, !readingHealth, busy == nil, section == .add else { return }
        if let lastHealthAttempt, Date().timeIntervalSince(lastHealthAttempt) < 30 { return }
        let generation = healthGeneration
        lastHealthAttempt = Date()
        readingHealth = true
        defer { readingHealth = false }
        do {
            let sample = try await monitoring.readHealth()
            guard generation == healthGeneration, online else { return }
            health = sample
            measuredAt = Date()
            healthError = nil
        } catch {
            guard generation == healthGeneration else { return }
            health = nil
            measuredAt = nil
            healthError = error.localizedDescription
            let connected = await ssh.reuseExisting()
            if !connected && generation == healthGeneration {
                online = false
                rulesReadOnly = true
                resetResult()
            }
        }
    }

    func restart(_ service: RouterService) async {
        guard online, busy == nil, service == .kvas ? profile.layout.kvasEnabled : profile.layout.nfqwsEnabled else { return }
        restarting = service
        busy = "Перезапуск " + service.rawValue + "…"
        restartMessage = nil
        invalidateHealth()
        // Restarting can reload the router configuration. Keep the entered URL
        // but require a new preview before writing from a previous snapshot.
        resetResult()
        savedSnapshot = nil
        rulesReadOnly = true
        do {
            try await cache.mutate { [monitoring] in try await monitoring.restart(service) }
            restartMessage = service.rawValue + " перезапущен."
        } catch {
            restartMessage = error.localizedDescription
        }
        restarting = nil
        busy = nil
        await refreshHealthIfNeeded()
    }

    func selectSection(_ next: PanelSection) async {
        guard section != next, busy == nil else { return }
        section = next
        removal = nil
        await rulesDidOpen()
    }

    func rulesDidOpen() async {
        guard section == .rules, busy == nil, removal == nil else { return }
        if online && (!rulesReadOnly || rulesError == nil) {
            await refreshRules(force: rulesReadOnly)
        } else {
            busy = "Чтение снимка…"
            defer { busy = nil }
            rulesReadOnly = true
            savedSnapshot = try? await cache.offline()
        }
    }

    func refreshRules(force: Bool = true) async {
        guard busy == nil else { return }
        removal = nil
        rulesStatus = nil
        rulesError = nil
        busy = "Чтение правил…"
        defer { busy = nil }
        await loadBrowserSnapshot(force: force)
    }

    private func loadBrowserSnapshot(force: Bool) async {
        do {
            let needsLiveRead = force || rulesReadOnly
            savedSnapshot = try await cache.read(from: management, force: needsLiveRead)
            if needsLiveRead { online = true }
            rulesReadOnly = false
        } catch {
            rulesReadOnly = true
            savedSnapshot = try? await cache.offline()
            rulesError = [rulesError, "Не удалось обновить список. " + error.localizedDescription]
                .compactMap { $0 }.joined(separator: "\n")
        }
    }

    func selectRule(_ rule: ActiveRule) {
        guard busy == nil, !rulesReadOnly, rule.canRemove, ruleSnapshot?.activeRules.contains(rule) == true else { return }
        rulesStatus = nil
        rulesError = nil
        removal = .rule(rule)
    }

    func selectListForRemoval(_ list: ActiveList) {
        guard busy == nil, !rulesReadOnly, list.canRemoveWhole, ruleSnapshot?.activeLists.contains(list) == true else { return }
        rulesStatus = nil
        rulesError = nil
        removal = .list(list)
    }

    func cancelRemoval() { removal = nil }

    func removeSelection() async {
        guard busy == nil, !rulesReadOnly, let selection = removal, let snapshot = ruleSnapshot else { return }
        removal = nil
        rulesError = nil
        busy = "Удаление и перезапуск nfqws…"
        defer { busy = nil }
        do {
            switch selection {
            case .rule(let rule):
                if rule.path == "hosts.list" { busy = "Удаление и обновление kvas…" }
                try await cache.mutate { [management] in try await management.remove(rule, snapshot: snapshot) }
                rulesStatus = "Удалено правило «\(rule.pattern)»."
            case .list(let list):
                try await cache.mutate { [management] in try await management.removeList(list.path, snapshot: snapshot) }
                rulesStatus = "Удалён список «\(list.name)»."
            }
        } catch {
            rulesError = error.localizedDescription
        }
        // Both views must use a fresh snapshot after a write or an uncertain SSH response.
        resetResult()
        busy = "Обновление списка…"
        await loadBrowserSnapshot(force: true)
    }

    func connect(force: Bool = false) async {
        guard busy == nil else { return }
        guard !profile.endpoint.host.isEmpty else { showsSettings = true; return }
        invalidateHealth()
        restartMessage = nil
        busy = force ? "Повторный вход…" : "Подключение…"
        defer { busy = nil }
        resetResult()
        savedSnapshot = nil
        removal = nil
        rulesStatus = nil
        rulesError = nil
        do {
            try Router.prepareResources()
            try await ssh.connect(force: force)
            _ = try await ssh.run("true")
            online = true
            if section == .rules || force {
                busy = "Чтение правил…"
                await loadBrowserSnapshot(force: force)
            }
        } catch {
            self.error = error.localizedDescription
            if section == .rules { rulesError = error.localizedDescription }
            online = (try? await ssh.run("true")) != nil
            if section == .rules {
                rulesReadOnly = true
                savedSnapshot = try? await cache.offline()
            }
        }
    }

    func cancelLinkPreview() {
        input = ""
    }

    func resetResult() {
        previewTask?.cancel()
        expanded = false
        snapshot = nil
        preview = nil
        hits = []
        matches = []
        serviceID = ""
        host = ""
        notice = nil
        error = nil
        catalogFailed = false
        step = .input
    }

    func inspect() async {
        guard busy == nil else { return }
        resetResult()
        busy = "Чтение списков…"
        defer { busy = nil }
        do {
            host = try SiteInput.host(input)
            let cached = try await cache.read(from: management)
            savedSnapshot = cached
            snapshot = cached.value
            hits = await previewBuilder.hits(host, in: cached.value, layout: profile.layout)
            if hits.isEmpty { await lookup() } else { step = .existing }
        } catch {
            self.error = error.localizedDescription
            if snapshot == nil && !host.isEmpty { online = (try? await ssh.run("true")) != nil }
        }
    }

    func continueLookup() async {
        guard busy == nil else { return }
        defer { busy = nil }
        await lookup()
    }

    private func lookup() async {
        busy = "Поиск в каталоге v2fly…"
        error = nil
        do {
            let result = try await catalog.lookup(host)
            catalogFailed = false
            matches = result.matches
            notice = result.notice
            if let first = matches.first, !first.id.hasPrefix("category-"), !first.id.hasPrefix("geolocation-"), first.id != "cn" {
                serviceID = first.id
            } else {
                serviceID = ""
                if !matches.isEmpty { notice = [notice, "Найдены общие категории. Их можно выбрать в списке наборов."].compactMap { $0 }.joined(separator: " ") }
            }
            step = .results
            updatePreview()
        } catch {
            catalogFailed = true
            self.error = error.localizedDescription
        }
    }

    func manual() {
        matches = []
        serviceID = ""
        notice = "Поиск в каталоге пропущен по вашему выбору."
        error = nil
        catalogFailed = false
        step = .results
        updatePreview()
    }

    private func updatePreview() {
        previewTask?.cancel()
        guard step == .results, let snapshot else { preview = nil; return }
        let service = matches.first { $0.id == serviceID }
        let layout = profile.layout
        if let service, service.rules.count > 300 {
            preview = nil
            previewTask = Task { [host, target, wildcard] in
                let prepared = await previewBuilder.build(host: host, service: service, target: target, wildcard: wildcard, snapshot: snapshot, layout: layout)
                if !Task.isCancelled { preview = prepared }
            }
        } else {
            preview = RulePreview(host: host, service: service, target: target, wildcard: wildcard, snapshot: snapshot, layout: layout)
        }
    }

    func save() async {
        guard online, busy == nil, targets.contains(target), let snapshot, let preview, !preview.additions.isEmpty else { return }
        busy = "Применение на роутере…"
        defer { busy = nil }
        do {
            let group = serviceID.isEmpty ? nil : serviceID
            savedSnapshot = nil
            try await cache.mutate { [management, target] in
                try await management.apply(preview.rules, target: target, group: group, snapshot: snapshot)
            }
            saved = "Добавлено правил: \(preview.additions.count) · \(target.title)"
            self.snapshot = nil
            self.preview = nil
            step = .saved
        } catch {
            let message = error.localizedDescription
            resetResult()
            self.error = message + "\nПеред следующей попыткой проверьте ссылку заново."
        }
    }
}
