#if os(macOS)
import Foundation

/// Claude Code on this Mac: where it keeps things, and its own command for adding an MCP server.
public struct ClaudeCode {
    public static let entry = "bureau"
    let environment: [String: String]
    public init(environment: [String: String] = ProcessInfo.processInfo.environment) { self.environment = environment }

    public var home: URL { URL(filePath: environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory(), directoryHint: .isDirectory) }
    private var configured: URL? { environment["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : URL(filePath: $0, directoryHint: .isDirectory) } }
    public var skills: URL { (configured ?? home.appending(path: ".claude")).appending(path: "skills", directoryHint: .isDirectory) }
    var settings: URL { (configured ?? home).appending(path: ".claude.json") }

    /// On the path, or where its installers put it: a shell that Terminal didn't set up may not know of it.
    public func command() -> URL? {
        let path = (environment["PATH"] ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        let usual = [".local/bin", ".claude/local"].map { home.appending(path: $0).path } + ["/opt/homebrew/bin", "/usr/local/bin"]
        return (path + usual).map { URL(filePath: $0).appending(path: "claude") }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    public enum Entry: Equatable { case none, ours(agent: String?), other }

    /// What's under Bureau's name for every project. Only read: Claude Code writes that file itself, all the time.
    public func current() -> Entry {
        guard let data = try? Data(contentsOf: settings), let all = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = all["mcpServers"] as? [String: Any], let found = servers[Self.entry] else { return .none }
        guard let e = found as? [String: Any], let command = e["command"] as? String, URL(filePath: command).lastPathComponent == "bureau",
              let args = e["args"] as? [String], args.first == "mcp" else { return .other }
        return .ours(agent: args.firstIndex(of: "--agent").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil })
    }

    public static func addArguments(_ server: [String]) -> [String] { ["mcp", "add", "--transport", "stdio", "--scope", "user", entry, "--"] + server }

    /// - Parameter server: the command Claude Code is to run, and its arguments.
    public func add(_ server: [String], with claude: URL) throws {
        if current() != .none { try remove(with: claude) }
        try run(claude, Self.addArguments(server))
    }

    public func remove(with claude: URL) throws { try run(claude, ["mcp", "remove", Self.entry, "--scope", "user"]) }

    private func run(_ claude: URL, _ arguments: [String]) throws {
        let p = Process()
        (p.executableURL, p.arguments, p.environment) = (claude, arguments, environment)
        (p.standardInput, p.standardOutput, p.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice, FileHandle.nullDevice)
        // Its own project settings mustn't come from wherever this was typed.
        p.currentDirectoryURL = home
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw CLIError.failure("Claude Code didn't take it.") }
    }

    /// For a person to paste.
    public static func quoted(_ words: [String]) -> String {
        words.map { $0.range(of: #"\A[A-Za-z0-9_@%+=:,./-]+\z"#, options: .regularExpression) != nil ? $0 : "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
    }
}
#endif
