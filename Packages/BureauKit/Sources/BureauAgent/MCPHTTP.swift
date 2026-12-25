import BureauCore
import Foundation

/// What MCP says about HTTP (its "Streamable HTTP" transport), apart from any socket: one message to a POST, one JSON
/// answer, and nothing kept between them. Serves the same versions as `MCPServer`: 2026-07-28, where headers repeat what
/// the body says and must agree with it, and the `initialize` ones before it.
/// https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http
public enum MCPHTTP {
    /// Room for the longest text an agent may write (256 KB), escaped as JSON in the worst way.
    public static let maxBodyBytes = 2 << 20

    /// The headers the rules look at.
    public struct Headers: Sendable {
        public var origin, contentType, accept, version, method, name: String?
        public init(origin: String? = nil, contentType: String? = nil, accept: String? = nil, version: String? = nil, method: String? = nil, name: String? = nil) {
            (self.origin, self.contentType, self.accept, self.version, self.method, self.name) = (origin, contentType, accept, version, method, name)
        }
    }

    public struct Reply: Sendable, Equatable {
        public var status: Int
        /// JSON. nil: no body.
        public var body: String?
        public init(status: Int, body: String? = nil) { (self.status, self.body) = (status, body) }
    }

    public struct Request: Sendable {
        public var id: Value
        public var method: String
        public var params: Fields
        public var isLegacy: Bool
    }

    public enum Message: Sendable {
        case answer(Reply)
        case request(Request)
    }

    private static let versionKey = "io.modelcontextprotocol/protocolVersion", capabilitiesKey = "io.modelcontextprotocol/clientCapabilities"
    /// `MCPServer`'s, which only the main actor can read.
    public static let modern = "2026-07-28", legacy = ["2025-11-25", "2025-06-18"]
    private static let versions = [modern] + legacy

    /// Refuses what's wrong whatever the body says, before any of it is read.
    /// - Parameter origins: the web pages that may call this. Agents' own servers send no origin.
    public static func refusal(_ h: Headers, origins: Set<String>) -> Reply? {
        if let origin = h.origin, !origins.contains(origin.lowercased()) { return Reply(status: 403) }
        guard h.contentType.map(mediaType) == "application/json" else { return Reply(status: 415) }
        // Clients should say they take both JSON and an event stream. One that says neither gets JSON all the same.
        if let accept = h.accept, !accept.split(separator: ",").contains(where: { ["application/json", "application/*", "*/*"].contains(mediaType(String($0))) }) {
            return Reply(status: 406)
        }
        return nil
    }

    private static func mediaType(_ text: String) -> String {
        text.prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces).lowercased()
    }

    public static func read(_ body: Data, _ h: Headers) -> Message {
        switch MCPServer.read(body) {
        case .bad(let answer): return .answer(Reply(status: 400, body: answer))
        case .ignored, .cancel:
            if let v = h.version, !versions.contains(v) { return .answer(Reply(status: 400)) }
            return .answer(Reply(status: 202))
        case .request(let id, let method, let params):
            func refuse(_ code: Int64, _ message: String, _ data: Value? = nil) -> Message {
                var error: Fields = ["code": .int(code), "message": .string(message)]
                error["data"] = data
                return .answer(Reply(status: 400, body: MCPServer.json(.object(["jsonrpc": "2.0", "id": id, "error": .object(error)]))))
            }
            func unsupported(_ v: String) -> Message {
                refuse(-32022, "Unsupported protocol version", .object(["supported": .array(versions.map(Value.string)), "requested": .string(v)]))
            }
            var meta: Fields = [:]
            if case .object(let m)? = params["_meta"] { meta = m }
            guard let version = meta[versionKey]?.string else {
                if h.version == modern { return refuse(-32020, "Header mismatch: MCP-Protocol-Version isn't in the request's _meta") }
                // The version that goes with an `initialize` is in its params, and `MCPServer` settles that.
                if method != "initialize", let v = h.version, !legacy.contains(v) { return unsupported(v) }
                return .request(Request(id: id, method: method, params: params, isLegacy: true))
            }
            guard h.version == version else { return refuse(-32020, "Header mismatch: MCP-Protocol-Version") }
            guard version == modern else { return unsupported(version) }
            guard h.method == method else { return refuse(-32020, "Header mismatch: Mcp-Method") }
            if method == "tools/call", let name = params["name"]?.string, h.name.flatMap(decoded) != name { return refuse(-32020, "Header mismatch: Mcp-Name") }
            guard case .object? = meta[capabilitiesKey] else { return refuse(-32602, "Each request needs its client capabilities in _meta") }
            return .request(Request(id: id, method: method, params: params, isLegacy: false))
        }
    }

    /// A header whose value isn't plain ASCII comes as `=?base64?…?=`.
    private static func decoded(_ value: String) -> String? {
        guard value.hasPrefix("=?base64?"), value.hasSuffix("?="), value.count >= 11 else { return value }
        return Data(base64Encoded: String(value.dropFirst(9).dropLast(2))).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// The status that goes with `MCPServer`'s answer: a method it doesn't have is a 404 since 2026-07-28.
    static func status(of answer: String, isLegacy: Bool) -> Int {
        struct Answer: Decodable { struct Failure: Decodable { var code: Int }; var error: Failure? }
        // Its keys are sorted, so a long result needn't be read again to know it isn't an error.
        guard !isLegacy, answer.hasPrefix("{\"error\""), let code = (try? JSONDecoder().decode(Answer.self, from: Data(answer.utf8)))?.error?.code else { return 200 }
        return switch code {
        case -32601: 404
        case -32022, -32020: 400
        default: 200
        }
    }
}
