import AppKit
import Foundation

struct RouteError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// The interactive SSH process uses the application itself as an OpenSSH askpass helper.
enum PasswordPrompt {
    @MainActor static func answer() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Вход по SSH"
        alert.informativeText = CommandLine.arguments.dropFirst().first ?? "Введите пароль SSH"
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 310, height: 28))
        field.placeholderString = "Пароль или парольная фраза"
        alert.accessoryView = field
        alert.addButton(withTitle: "Войти")
        alert.addButton(withTitle: "Отмена")
        alert.window.initialFirstResponder = field
        let pasteShortcut = FieldEditorPasteShortcut(window: alert.window)
        let response = withExtendedLifetime(pasteShortcut) { alert.runModal() }
        guard response == .alertFirstButtonReturn else { return 1 }
        FileHandle.standardOutput.write(Data((field.stringValue + "\n").utf8))
        return 0
    }
}

private final class ReadBuffer: @unchecked Sendable {
    var data = Data()
}

private enum OpenSSH {
    static func execute(_ args: [String], input: Data? = nil, askpass: Bool = false) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            try executeBlocking(args, input: input, askpass: askpass)
        }.value
    }

    private static func executeBlocking(_ args: [String], input: Data?, askpass: Bool) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "C"
        if askpass {
            guard let helper = Bundle.main.executableURL?.path else { throw RouteError("Не найден помощник для ввода пароля.") }
            env["SSH_ASKPASS"] = helper
            env["SSH_ASKPASS_REQUIRE"] = "force"
            env["ROUTEMENU_ASKPASS"] = "1"
            env["DISPLAY"] = env["DISPLAY"] ?? ":0"
        }
        process.environment = env
        let stdout = Pipe(), stderr = Pipe(), stdin = Pipe()
        process.standardInput = input == nil ? FileHandle.nullDevice : stdin.fileHandleForReading
        // The background master can inherit descriptors after forking. It must not
        // hold the pipes used by the parent to wait for the SSH client.
        process.standardOutput = askpass ? FileHandle.nullDevice : stdout.fileHandleForWriting
        process.standardError = askpass ? FileHandle.nullDevice : stderr.fileHandleForWriting
        try process.run()
        stdout.fileHandleForWriting.closeFile()
        stderr.fileHandleForWriting.closeFile()
        stdin.fileHandleForReading.closeFile()
        let group = DispatchGroup(), out = ReadBuffer(), err = ReadBuffer()
        for (pipe, buffer) in [(stdout, out), (stderr, err)] {
            DispatchQueue.global(qos: .utility).async(group: group) {
                buffer.data = pipe.fileHandleForReading.readDataToEndOfFile()
            }
        }
        if let input {
            try? stdin.fileHandleForWriting.write(contentsOf: input)
        }
        stdin.fileHandleForWriting.closeFile()
        process.waitUntilExit()
        group.wait()
        guard process.terminationStatus == 0 else {
            let message = String(decoding: err.data.prefix(2048), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw RouteError(message.isEmpty ? "SSH не установил соединение. Проверьте пароль, сеть и доверенный ключ роутера." : message)
        }
        return out.data
    }
}

struct SSHClient: Sendable {
    private let endpoint: SSHEndpoint
    private let session: SSHSession

    init(endpoint: SSHEndpoint) {
        self.endpoint = endpoint
        session = SSHSession(endpoint: endpoint)
    }

    func reuseExisting() async -> Bool { await session.reuseExisting() }
    func connect(force: Bool = false) async throws { try await session.connect(force: force) }
    func run(_ command: String, input: Data? = nil) async throws -> Data {
        try endpoint.validate()
        let socket = await session.socket
        return try await OpenSSH.execute(SSHSession.options(socket) + endpoint.options + ["-o", "ControlMaster=no", "-o", "BatchMode=yes",
            "-o", "PreferredAuthentications=none", "-T", "--", endpoint.host, command], input: input)
    }
}

actor SSHSession {
    typealias ControlCommand = @Sendable ([String], Bool) async throws -> Void
    private let execute: ControlCommand
    private let defaults: UserDefaults
    private let endpoint: SSHEndpoint
    private let shared: String?
    private let preference: String?
    private(set) var socket: String

    init(endpoint: SSHEndpoint, suiteName: String? = nil, execute: @escaping ControlCommand = { args, askpass in
        _ = try await OpenSSH.execute(args, askpass: askpass)
    }) {
        self.endpoint = endpoint
        shared = endpoint == .legacy ? "~/.ssh/cm-keenetic-%C" : nil
        preference = try? endpoint.preferenceKey
        self.execute = execute
        defaults = suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
        // Accept previous releases' a/b slots as well as per-connection paths.
        if let preference, let saved = defaults.string(forKey: preference),
           saved.range(of: #"^~/\.ssh/(routemenu-[ab]|rm-[0-9A-F]{10})-%C\z"#, options: .regularExpression) != nil {
            socket = saved
        } else {
            socket = shared ?? Self.newPath()
        }
    }

    private static func newPath() -> String { "~/.ssh/rm-\(UUID().uuidString.suffix(10))-%C" }

    static func options(_ path: String) -> [String] {
        ["-S", path, "-o", "ConnectTimeout=8", "-o", "StrictHostKeyChecking=yes", "-o", "ForwardAgent=no",
         "-o", "ClearAllForwardings=yes", "-o", "ServerAliveInterval=45", "-o", "ServerAliveCountMax=3"]
    }

    private func isOpen(_ path: String) async -> Bool {
        guard (try? endpoint.validate()) != nil else { return false }
        return (try? await execute(Self.options(path) + endpoint.options + ["-O", "check", "--", endpoint.host], false)) != nil
    }

    func reuseExisting() async -> Bool {
        if await isOpen(socket) { return true }
        if let shared, socket != shared, await isOpen(shared) {
            socket = shared
            if let preference { defaults.removeObject(forKey: preference) }
            return true
        }
        return false
    }

    func connect(force: Bool) async throws {
        try endpoint.validate()
        if !force, await reuseExisting() { return }
        let old = socket
        // A dead master's socket may still occupy its pathname. OpenSSH can
        // authenticate successfully but disable multiplexing on that path.
        let next = Self.newPath()
        try await execute(Self.options(next) + endpoint.options + ["-o", "ControlMaster=yes", "-o", "ControlPersist=10m",
            "-o", "NumberOfPasswordPrompts=1", "-fNT", "--", endpoint.host], true)
        do {
            try await execute(Self.options(next) + endpoint.options + ["-O", "check", "--", endpoint.host], false)
        } catch {
            throw RouteError("Не удалось проверить управляющий SSH-сокет. \(error.localizedDescription)")
        }
        socket = next
        if let preference { defaults.set(next, forKey: preference) }
        if force, old != shared {
            try? await execute(Self.options(old) + endpoint.options + ["-O", "exit", "--", endpoint.host], false)
        }
    }
}
