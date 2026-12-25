import Foundation

/// A failure the CLI reports and exits on. Messages go to stderr, so they never contain to-do content, titles, list
/// names, search words or tokens: anything like that is printed to stdout by the command before it throws.
public struct CLIError: Error, Equatable, CustomStringConvertible {
    public enum Code: String, Sendable, Codable {
        /// Exit 1: a general failure.
        case failure
        /// Exit 1: several to-dos or lists match; the candidates were printed to stdout.
        case ambiguous
        /// Exit 1: nothing matches.
        case notFound
        /// Exit 2: the arguments can't be used.
        case usage
        /// Exit 3: no connection is saved, or the server refused this device.
        case notConnected
    }

    public var code: Code
    public var message: String
    /// The command already printed its JSON, which says what went wrong: a second document would make stdout invalid.
    public var printedJSON: Bool

    public init(_ code: Code, _ message: String, printedJSON: Bool = false) {
        self.code = code
        self.message = message
        self.printedJSON = printedJSON
    }

    public static func failure(_ m: String) -> CLIError { CLIError(.failure, m) }
    public static func usage(_ m: String) -> CLIError { CLIError(.usage, m) }
    public static let notConnected = CLIError(.notConnected, "Not connected. Run `bureau connect` first.")

    public var exitCode: Int32 {
        switch code {
        case .failure, .ambiguous, .notFound: 1
        case .usage: 2
        case .notConnected: 3
        }
    }

    public var description: String { message }
}
