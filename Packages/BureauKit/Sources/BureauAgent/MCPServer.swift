import BureauCore
import Foundation

/// What the protocol layer serves: a set of tools that may change with the key's permissions.
@MainActor
public protocol ToolHost: AnyObject {
    var instructions: String { get }
    /// Called before `instructions` are given, to find out what they depend on.
    func prepare() async
    func tools() async throws -> [Tool]
    /// Whether there's a tool by that name now. Asked before every call, so it needn't be asked of the server.
    func offers(_ name: String) async throws -> Bool
    /// Throws `ToolFailure` for anything the model should read and act on.
    func call(_ name: String, _ arguments: Fields) async throws -> Value
    /// The same, with any pictures.
    func answer(_ name: String, _ arguments: Fields) async throws -> ToolAnswer
}

/// What a tool found, and pictures to go with it.
public struct ToolAnswer: Sendable {
    public struct Picture: Sendable {
        public var data: Data, mime: String
        public init(data: Data, mime: String) { (self.data, self.mime) = (data, mime) }
    }
    public var value: Value
    public var pictures: [Picture]
    public init(_ value: Value, pictures: [Picture] = []) { (self.value, self.pictures) = (value, pictures) }
}

public extension ToolHost {
    func prepare() async {}
    func answer(_ name: String, _ arguments: Fields) async throws -> ToolAnswer { ToolAnswer(try await call(name, arguments)) }
    func offers(_ name: String) async throws -> Bool { try await tools().contains { $0.name == name } }
}

public struct Tool: Sendable {
    public var name: String
    public var description: String
    public var input: Value
    public var readOnly: Bool
    /// For people, in a client's list of tools.
    public var title: String = ""
    /// Whether it can replace something that was there, rather than only add.
    public var destructive = false
    /// Whether doing it again changes nothing more.
    public var idempotent = false

    var json: Value {
        .object(["name": .string(name), "title": .string(title), "description": .string(description), "inputSchema": input,
                 // Nothing here reaches further than the owner's own Bureau.
                 "annotations": .object(["title": .string(title), "readOnlyHint": .bool(readOnly), "destructiveHint": .bool(destructive),
                                         "idempotentHint": .bool(idempotent || readOnly), "openWorldHint": false])])
    }
}

/// A tool call that didn't work, in words for the model.
public struct ToolFailure: Error, Equatable {
    public var message: String
    public init(_ message: String) { self.message = message }
}

/// The Model Context Protocol over stdio, tools only. Speaks 2026-07-28, where every request carries its version and
/// there's no handshake, and the `initialize` versions before it, which clients still use.
/// https://modelcontextprotocol.io/specification/2026-07-28
@MainActor
public final class MCPServer {
    public static let modern = "2026-07-28"
    public static let legacy = ["2025-11-25", "2025-06-18"]
    private static let versionKey = "io.modelcontextprotocol/protocolVersion"
    private static let capabilitiesKey = "io.modelcontextprotocol/clientCapabilities"
    private static let infoKey = "io.modelcontextprotocol/serverInfo"
    static let info: Value = .object(["name": "bureau", "title": "Bureau", "version": "1.0.0"])

    private struct RPCError: Error {
        var code: Int64
        var message: String
        var data: Value?
    }

    private let host: any ToolHost
    /// An `initialize` settles the older protocol for the life of the process.
    private var isLegacy = false

    /// - Parameter isLegacy: over HTTP nothing is kept between requests, so the caller says which protocol each is in.
    public init(host: any ToolHost, isLegacy: Bool = false) { (self.host, self.isLegacy) = (host, isLegacy) }

    /// What a line from the client is, before anything is done about it.
    public enum Incoming: Sendable {
        case request(id: Value, method: String, params: Fields)
        case cancel(id: Value)
        case ignored
        /// Answer with this at once.
        case bad(String)
    }

    public nonisolated static func read(_ line: Data) -> Incoming {
        guard let json = try? JSONSerialization.jsonObject(with: line, options: .fragmentsAllowed) else {
            return .bad(error(.null, RPCError(code: -32700, message: "Parse error")))
        }
        guard case .object(let m) = Value(json: json), m["jsonrpc"] == "2.0" else { return .bad(error(.null, RPCError(code: -32600, message: "Invalid Request"))) }
        var params: Fields = [:]
        if case .object(let p)? = m["params"] { params = p }
        guard let method = m["method"]?.string else {
            // This server asks clients nothing, so an answer to something is nothing to it.
            if m["result"] != nil || m["error"] != nil { return .ignored }
            return .bad(error(.null, RPCError(code: -32600, message: "Invalid Request")))
        }
        guard let id = m["id"] else {
            if method == "notifications/cancelled", let id = params["requestId"] { return .cancel(id: id) }
            return .ignored
        }
        switch id {
        case .string, .int: return .request(id: id, method: method, params: params)
        default: return .bad(error(.null, RPCError(code: -32600, message: "Invalid Request")))
        }
    }

    /// Answers one request, as the line to send.
    public func answer(id: Value, method: String, params: Fields) async -> String {
        do {
            var result = try await respond(method, params)
            if !isLegacy {
                result["resultType"] = "complete"
                result["_meta"] = .object([Self.infoKey: Self.info])
            }
            return Self.line(["jsonrpc": "2.0", "id": id, "result": .object(result)])
        } catch let e as RPCError {
            return Self.error(id, e)
        } catch let e as ToolFailure {
            return Self.error(id, RPCError(code: -32603, message: e.message))
        } catch {
            return Self.error(id, RPCError(code: -32603, message: "Internal error"))
        }
    }

    private func respond(_ method: String, _ params: Fields) async throws -> Fields {
        if method == "initialize" {
            isLegacy = true
            await host.prepare()
            let asked = params["protocolVersion"]?.string ?? ""
            return ["protocolVersion": .string(Self.legacy.contains(asked) ? asked : Self.legacy[0]), "capabilities": .object(["tools": .object([:])]),
                    "serverInfo": Self.info, "instructions": .string(host.instructions)]
        }
        if !isLegacy { try Self.checkMeta(params) }
        switch method {
        case "ping" where isLegacy:
            return [:]
        case "server/discover" where !isLegacy:
            await host.prepare()
            return ["supportedVersions": .array([.string(Self.modern)] + Self.legacy.map(Value.string)), "capabilities": .object(["tools": .object([:])]),
                    "instructions": .string(host.instructions), "ttlMs": 300_000, "cacheScope": "private"]
        case "tools/list":
            let tools = try await host.tools().map(\.json)
            var result: Fields = ["tools": .array(tools)]
            // Private and short: it depends on what the key may do, which I can change at any time.
            if !isLegacy { result["ttlMs"] = 60_000; result["cacheScope"] = "private" }
            return result
        case "tools/call":
            guard let name = params["name"]?.string else { throw RPCError(code: -32602, message: "Missing tool name") }
            var arguments: Fields = [:]
            switch params["arguments"] {
            case .object(let a)?: arguments = a
            case nil, .null?: break
            default: throw RPCError(code: -32602, message: "Arguments must be an object")
            }
            // A tool the key's permissions don't allow is as unknown as one that was never there.
            do {
                guard try await host.offers(name) else { throw RPCError(code: -32602, message: "Unknown tool") }
                let answer = try await host.answer(name, arguments)
                let text = Value.object(["type": "text", "text": .string(Self.json(answer.value))])
                guard !answer.pictures.isEmpty else { return ["content": .array([text]), "structuredContent": answer.value, "isError": false] }
                // Some clients give the model only the structured part when there is one, and the pictures would be lost.
                return ["content": .array([text] + answer.pictures.map {
                    .object(["type": "image", "data": .string($0.data.base64EncodedString()), "mimeType": .string($0.mime)])
                }), "isError": false]
            } catch let e as ToolFailure {
                return ["content": .array([.object(["type": "text", "text": .string(e.message)])]), "isError": true]
            }
        default:
            throw RPCError(code: -32601, message: "Method not found")
        }
    }

    private static func checkMeta(_ params: Fields) throws {
        guard case .object(let meta)? = params["_meta"], let version = meta[versionKey]?.string, case .object? = meta[capabilitiesKey] else {
            throw RPCError(code: -32602, message: "Each request needs its protocol version and client capabilities in _meta, or an initialize first")
        }
        guard version == modern else {
            throw RPCError(code: -32022, message: "Unsupported protocol version",
                           data: .object(["supported": .array([.string(modern)] + legacy.map(Value.string)), "requested": .string(version)]))
        }
    }

    // MARK: JSON

    nonisolated static func json(_ value: Value) -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? e.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }

    private nonisolated static func line(_ message: Fields) -> String { json(.object(message)) }

    private nonisolated static func error(_ id: Value, _ e: RPCError) -> String {
        var body: Fields = ["code": .int(e.code), "message": .string(e.message)]
        body["data"] = e.data
        return line(["jsonrpc": "2.0", "id": id, "error": .object(body)])
    }

    // MARK: Serving

    /// Serves lines until the input ends. Requests are answered one at a time, in order; one the client cancels is
    /// dropped, and answered with nothing. When input ends, what's already asked for gets a moment to finish.
    public func serve(_ lines: AsyncStream<Data>, grace: Duration = .seconds(5), send: @escaping @MainActor (String) -> Void) async {
        var running: [Value: (number: Int, task: Task<Void, Never>)] = [:]
        var last: Task<Void, Never>?, number = 0
        for await line in lines {
            switch Self.read(line) {
            case .ignored: break
            case .bad(let answer): send(answer)
            case .cancel(let id): running.removeValue(forKey: id)?.task.cancel()
            case .request(let id, let method, let params):
                let previous = last
                number += 1
                let mine = number
                let task = Task { @MainActor in
                    await previous?.value
                    guard !Task.isCancelled else { return }
                    let answer = await self.answer(id: id, method: method, params: params)
                    if !Task.isCancelled { send(answer) }
                }
                running[id] = (mine, task)
                last = task
                Task { @MainActor in
                    await task.value
                    if running[id]?.number == mine { running[id] = nil }
                }
            }
        }
        guard let last else { return }
        let left = running.values.map(\.task)
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let once = Once()
            Task { await last.value; if once.claim() { c.resume() } }
            Task { try? await Task.sleep(for: grace); if once.claim() { for t in left { t.cancel() }; c.resume() } }
        }
    }

    /// Standard input, a message to a line. Read here byte by byte, since Foundation's line readers also split at
    /// characters JSON may hold.
    public nonisolated static func standardInput() -> AsyncStream<Data> {
        AsyncStream { c in
            Thread.detachNewThread {
                var buffer = Data()
                while true {
                    let chunk = FileHandle.standardInput.availableData
                    if chunk.isEmpty {
                        if !buffer.isEmpty { c.yield(buffer) }   // a last line without its end
                        break
                    }
                    var rest = chunk[...]
                    while let end = rest.firstIndex(of: 0x0A) {
                        buffer.append(rest[rest.startIndex..<end])
                        if buffer.contains(where: { $0 != 0x20 && $0 != 0x0D && $0 != 0x09 }) { c.yield(buffer) }
                        buffer = Data()
                        rest = rest[(end + 1)...]
                    }
                    buffer.append(rest)
                    if buffer.count > 16 << 20 { break }   // no message is this long
                }
                c.finish()
            }
        }
    }
}

extension Value {
    /// From `JSONSerialization`. A fraction, which no field here takes, becomes its text rather than failing the message.
    init(json: Any) {
        switch json {
        case let n as NSNumber:
            // A Bool bridges to a number too, and only its type says which it was.
            if String(cString: n.objCType) == "c" { self = .bool(n.boolValue) } else if let i = Int64(exactly: n) { self = .int(i) } else { self = .string(n.stringValue) }
        case let s as String: self = .string(s)
        case let a as [Any]: self = .array(a.map(Value.init(json:)))
        case let o as [String: Any]: self = .object(o.mapValues(Value.init(json:)))
        default: self = .null
        }
    }
}
