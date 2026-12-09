import Darwin
import Foundation

struct SavedRouterSnapshot {
    let value: RouterSnapshot
    let readAt: Date
    let predatesMutation: Bool
}

// The disk file contains only snapshot.sh output. Serializing refreshes and
// mutations prevents an older SSH read from publishing over a newer change.
actor RouterSnapshotCache {
    static let lifetime: TimeInterval = 5 * 60
    static let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("RouteMenu/RouterSnapshots", isDirectory: true)
    private let basename: String
    private let directory: URL
    private let clock: @Sendable () -> Date
    private var file: URL { directory.appendingPathComponent(basename + "-v1.snapshot") }

    private var previous: URL { directory.appendingPathComponent(basename + "-v1.previous") }

    init(directory: URL = RouterSnapshotCache.root, basename: String = "rules", clock: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory
        self.basename = basename
        self.clock = clock
    }

    private func lock() async throws -> Int32 {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let fd = open(directory.appendingPathComponent(basename + ".lock").path,
                      O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        do {
            while flock(fd, LOCK_EX | LOCK_NB) != 0 {
                guard errno == EWOULDBLOCK || errno == EINTR else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            return fd
        } catch { close(fd); throw error }
    }

    private func saved(at url: URL, maxAge: TimeInterval? = nil) -> SavedRouterSnapshot? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let date = attrs[.modificationDate] as? Date else { return nil }
        if let maxAge {
            let age = clock().timeIntervalSince(date)
            guard age >= 0, age < maxAge else { return nil }
        }
        guard let bytes = try? Data(contentsOf: url), let value = try? RouterSnapshot(data: bytes) else { return nil }
        return SavedRouterSnapshot(value: value, readAt: date, predatesMutation: url == previous)
    }

    func offline() async throws -> SavedRouterSnapshot? {
        let fd = try await lock()
        defer { close(fd) }
        return saved(at: file) ?? saved(at: previous)
    }

    func read(from router: any RuleManagement, force: Bool = false) async throws -> SavedRouterSnapshot {
        let fd = try await lock()
        defer { close(fd) }
        if !force, let cached = saved(at: file, maxAge: Self.lifetime) { return cached }
        let bytes = try await router.readRuleData()
        let value = try RouterSnapshot(data: bytes)
        let date = clock()
        let staging = directory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: staging) }
        guard FileManager.default.createFile(atPath: staging.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw RouteError("Не удалось создать файл снимка RouteMenu.")
        }
        let handle = try FileHandle(forWritingTo: staging)
        do { try handle.write(contentsOf: bytes); try handle.close() }
        catch { try? handle.close(); throw error }
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: staging.path)
        guard rename(staging.path, file.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        try? FileManager.default.removeItem(at: previous)
        return SavedRouterSnapshot(value: value, readAt: date, predatesMutation: false)
    }

    func mutate(_ operation: @Sendable () async throws -> Void) async throws {
        let fd = try await lock()
        defer { close(fd) }
        // Invalidate before SSH. A crash or lost response must also force the
        // next reader to inspect the router. The router checks the preview hash.
        // Preserve the last known state for explicitly read-only offline use.
        if rename(file.path, previous.path) != 0 && errno != ENOENT {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try await operation()
    }
}
