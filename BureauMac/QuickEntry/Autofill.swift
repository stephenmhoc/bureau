import Foundation
import Synchronization

/// The app that was in front when Quick Entry with Autofill was pressed.
nonisolated struct FrontApp: Equatable, Sendable {
    var pid: pid_t
    var bundleID: String
    var name: String
}

/// What was read from the app in front, already cleaned up. Its text is another app's: only ever literal text.
nonisolated struct CapturedItem: Equatable, Sendable {
    var title: String
    /// Links back to the item, or to each of several selected ones.
    var links: [String]

    var notes: String { links.joined(separator: "\n") }

    /// Nil when nothing usable is left. An item without a title of its own is called after its link.
    init?(title: String?, links: [String?]) {
        let links = links.compactMap { $0.flatMap(AutofillText.link) }
        let title = title.map(AutofillText.title) ?? ""
        guard let name = title.isEmpty ? links.first.map(AutofillText.title) : title else { return nil }
        self.title = name
        self.links = links
    }
}

nonisolated enum AutofillResult: Equatable, Sendable {
    case captured(CapturedItem)
    /// Nothing selected, an app that has nothing to say, or no answer in time.
    case nothing
    case privateWindow
    /// macOS hasn't asked about this app yet; it is asking now.
    case asking(app: String)
    /// Turned off for this app in System Settings.
    case refused(app: String)
}

/// Makes titles and links from other apps safe to keep.
nonisolated enum AutofillText {
    static let maxTitle = 300
    static let maxLink = 4000

    /// One line, without control characters or the invisible ones that reorder text.
    static func title(_ raw: String) -> String {
        var scalars = String.UnicodeScalarView()
        // Bounded by scalars too: one character can be any number of them.
        for s in raw.unicodeScalars.prefix(maxTitle * 8) {
            if s.properties.isWhitespace || s.properties.generalCategory == .control {
                scalars.append(" ")
            } else if !s.properties.isBidiControl, s != "\u{FEFF}" {
                scalars.append(s)
            }
        }
        let line = String(scalars).split(separator: " ").joined(separator: " ")
        return line.count > maxTitle ? line.prefix(maxTitle - 1) + "…" : line
    }

    /// The link without any user name and password, or nil unless it is an http, https, message or file URL.
    /// One that's too long is dropped, as part of a link goes nowhere.
    static func link(_ raw: String) -> String? {
        guard raw.utf8.count <= maxLink,
              !raw.unicodeScalars.contains(where: { $0.properties.isWhitespace || $0.properties.generalCategory == .control || $0.properties.isBidiControl }),
              var parts = URLComponents(string: raw), let scheme = parts.scheme?.lowercased() else { return nil }
        switch scheme {
        case "http", "https":
            guard let host = parts.host, !host.isEmpty else { return nil }
        case "file":
            guard ["", "localhost"].contains(parts.host ?? ""), parts.path.hasPrefix("/") else { return nil }
        case "message":
            // What looks like a user name there is the start of the message's id, but there's never a password.
            guard parts.password == nil, raw.dropFirst("message:".count).contains(where: { $0 != "/" }) else { return nil }
            return raw
        default:
            return nil
        }
        parts.user = nil
        parts.password = nil
        guard let link = parts.string, link.utf8.count <= maxLink else { return nil }
        return link
    }

    /// Mail's link to a message, from its Message-ID.
    static func messageLink(id: String) -> String? {
        let id = id.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t\r\n"))
        guard !id.isEmpty, !id.unicodeScalars.contains(where: { $0.properties.isWhitespace || $0.properties.generalCategory == .control }),
              let encoded = id.addingPercentEncoding(withAllowedCharacters: messageIDCharacters) else { return nil }
        return "message://%3C\(encoded)%3E"
    }

    private static let messageIDCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
}

/// Reads the item in front. Blocking, so only called off the main thread; stops by itself around `deadline`.
nonisolated protocol FrontItemReading: Sendable {
    func read(_ app: FrontApp, deadline: ContinuousClock.Instant) -> AutofillResult
}

nonisolated enum Autofill {
    static let timeout: Duration = .seconds(1)

    /// Reads off the main thread, and answers `.nothing` when that takes longer than `timeout`, however stuck the
    /// other app is; a later answer is dropped.
    static func capture(_ app: FrontApp, with reader: any FrontItemReading, timeout: Duration = timeout) async -> AutofillResult {
        await withCheckedContinuation { continuation in
            let answer = FirstAnswer(continuation)
            let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
            DispatchQueue.global(qos: .userInitiated).async {
                answer.give(reader.read(app, deadline: .now + timeout))
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + seconds) {
                answer.give(.nothing)
            }
        }
    }

    private final class FirstAnswer: Sendable {
        private let continuation: Mutex<CheckedContinuation<AutofillResult, Never>?>

        init(_ continuation: CheckedContinuation<AutofillResult, Never>) { self.continuation = Mutex(continuation) }

        func give(_ result: AutofillResult) {
            continuation.withLock { waiting in
                waiting?.resume(returning: result)
                waiting = nil
            }
        }
    }
}
