#if canImport(Darwin)
import Darwin
import Foundation

/// Reads `bureau connect`'s setup link without it ever being a command-line argument, where it would land in the shell
/// history and in `ps` for any process to see (and an unquoted `&` would split it anyway).
public enum SetupLinkInput {
    /// Said when a link is passed as an argument. Never repeats the link.
    public static let argumentRefused = """
        Don't pass the setup link as an argument: it holds the device token, and arguments are kept in your shell \
        history and shown to other processes. Run `bureau connect` and paste it at the prompt, or pipe it in, as in \
        `pbpaste | bureau connect`. The token you passed may already be in your shell history: make a new one with \
        `scripts/deploy.sh new-token <device>`.
        """

    /// From a terminal, a prompt that doesn't echo what's pasted; otherwise everything on stdin.
    public static func read(prompt question: String = "Setup link (not shown as you paste): ", missing: String = missingLink) throws -> String {
        let text = isatty(STDIN_FILENO) == 1 ? try prompt(question) : String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
        return try link(in: text, missing: missing)
    }

    public static let missingLink = "No setup link was given. Paste the bureau://connect link from `scripts/deploy.sh new-token <device>`."

    /// The first line with anything on it, trimmed.
    public static func link(in text: String, missing: String = missingLink) throws -> String {
        guard let line = text.split(whereSeparator: \.isNewline).lazy
            .map({ $0.trimmingCharacters(in: .whitespaces) }).first(where: { !$0.isEmpty })
        else { throw CLIError.usage(missing) }
        return line
    }

    /// Asks on the terminal itself, with echo off.
    private static func prompt(_ question: String) throws -> String {
        var buffer = [CChar](repeating: 0, count: 4096)
        defer { buffer.withUnsafeMutableBufferPointer { p in for i in p.indices { p[i] = 0 } } }
        guard readpassphrase(question, &buffer, buffer.count, RPP_REQUIRE_TTY) != nil else {
            throw CLIError.failure("Couldn't read from the terminal.")
        }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
#endif
