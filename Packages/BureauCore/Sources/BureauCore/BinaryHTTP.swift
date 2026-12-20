import Foundation

/// Known-length Binary HTTP messages (RFC 9292): a whole HTTP request or response as bytes, so it can be sealed.
public enum BinaryHTTP {
    public struct Request: Sendable, Equatable {
        public var method: String
        public var scheme: String
        public var authority: String
        public var path: String
        public var headers: [(name: String, value: String)]
        public var body: Data

        public init(method: String, scheme: String = "https", authority: String, path: String,
                    headers: [(name: String, value: String)] = [], body: Data = Data()) {
            self.method = method
            self.scheme = scheme
            self.authority = authority
            self.path = path
            self.headers = headers
            self.body = body
        }

        public func header(_ name: String) -> String? {
            headers.first { $0.name.lowercased() == name.lowercased() }?.value
        }

        public static func == (a: Request, b: Request) -> Bool {
            a.method == b.method && a.scheme == b.scheme && a.authority == b.authority && a.path == b.path
                && a.headers.map(\.name) == b.headers.map(\.name) && a.headers.map(\.value) == b.headers.map(\.value)
                && a.body == b.body
        }
    }

    public struct Response: Sendable, Equatable {
        public var status: Int
        public var headers: [(name: String, value: String)]
        public var body: Data

        public init(status: Int, headers: [(name: String, value: String)] = [], body: Data = Data()) {
            self.status = status
            self.headers = headers
            self.body = body
        }

        public func header(_ name: String) -> String? {
            headers.first { $0.name.lowercased() == name.lowercased() }?.value
        }

        public static func == (a: Response, b: Response) -> Bool {
            a.status == b.status && a.headers.map(\.name) == b.headers.map(\.name)
                && a.headers.map(\.value) == b.headers.map(\.value) && a.body == b.body
        }
    }

    public enum Failure: Error, Equatable { case truncated, unsupportedFraming(UInt64), malformed(String) }

    // MARK: Encoding

    public static func encode(_ r: Request) -> Data {
        var out = Data()
        VarInt.append(0, to: &out)
        for part in [r.method, r.scheme, r.authority, r.path] { appendBytes(Data(part.utf8), to: &out) }
        appendFields(r.headers, to: &out)
        appendBytes(r.body, to: &out)
        VarInt.append(0, to: &out)   // no trailers
        return out
    }

    public static func encode(_ r: Response) -> Data {
        var out = Data()
        VarInt.append(1, to: &out)
        VarInt.append(UInt64(r.status), to: &out)
        appendFields(r.headers, to: &out)
        appendBytes(r.body, to: &out)
        VarInt.append(0, to: &out)
        return out
    }

    // MARK: Decoding (accepts the truncated forms the RFC allows)

    public static func decodeRequest(_ data: Data) throws -> Request {
        var r = Reader(data)
        let framing = try r.varint()
        guard framing == 0 else { throw Failure.unsupportedFraming(framing) }
        let method = try r.string(), scheme = try r.string(), authority = try r.string(), path = try r.string()
        let headers = r.atEnd ? [] : try r.fields()
        let body = r.atEnd ? Data() : try r.bytes()
        if !r.atEnd { _ = try r.fields() }   // trailers, ignored
        try r.expectPaddingOnly()
        return Request(method: method, scheme: scheme, authority: authority, path: path, headers: headers, body: body)
    }

    public static func decodeResponse(_ data: Data) throws -> Response {
        var r = Reader(data)
        let framing = try r.varint()
        guard framing == 1 else { throw Failure.unsupportedFraming(framing) }
        var status = try r.varint()
        while (100...199).contains(status) {   // informational responses: skip
            _ = try r.fields()
            status = try r.varint()
        }
        guard (200...599).contains(status) else { throw Failure.malformed("status \(status)") }
        let headers = r.atEnd ? [] : try r.fields()
        let body = r.atEnd ? Data() : try r.bytes()
        if !r.atEnd { _ = try r.fields() }
        try r.expectPaddingOnly()
        return Response(status: Int(status), headers: headers, body: body)
    }

    // MARK: Helpers

    static func appendBytes(_ d: Data, to out: inout Data) {
        VarInt.append(UInt64(d.count), to: &out)
        out.append(d)
    }

    static func appendFields(_ fields: [(name: String, value: String)], to out: inout Data) {
        var section = Data()
        for f in fields {
            appendBytes(Data(f.name.lowercased().utf8), to: &section)
            appendBytes(Data(f.value.utf8), to: &section)
        }
        appendBytes(section, to: &out)
    }

    struct Reader {
        let data: Data
        var pos: Int

        init(_ data: Data) { self.data = data; self.pos = data.startIndex }

        var atEnd: Bool { pos >= data.endIndex }

        mutating func varint() throws -> UInt64 {
            guard let (v, n) = VarInt.read(data, at: pos) else { throw Failure.truncated }
            pos += n
            return v
        }

        mutating func bytes() throws -> Data {
            let len = Int(try varint())
            guard data.endIndex - pos >= len else { throw Failure.truncated }
            defer { pos += len }
            return data[pos..<(pos + len)]
        }

        mutating func string() throws -> String {
            guard let s = String(data: try bytes(), encoding: .utf8) else { throw Failure.malformed("not UTF-8") }
            return s
        }

        mutating func fields() throws -> [(name: String, value: String)] {
            var inner = Reader(try bytes())
            var out: [(name: String, value: String)] = []
            while !inner.atEnd { out.append((try inner.string(), try inner.string())) }
            return out
        }

        func expectPaddingOnly() throws {
            guard data[pos...].allSatisfy({ $0 == 0 }) else { throw Failure.malformed("trailing data") }
        }
    }
}

/// QUIC variable-length integers (RFC 9000 §16), used by Binary HTTP.
public enum VarInt {
    public static func append(_ v: UInt64, to out: inout Data) {
        switch v {
        case 0..<64:
            out.append(UInt8(v))
        case 64..<16_384:
            out.append(UInt8(0x40 | (v >> 8))); out.append(UInt8(truncatingIfNeeded: v))
        case 16_384..<1_073_741_824:
            for i in (0..<4).reversed() { out.append(UInt8(truncatingIfNeeded: v >> UInt64(8 * i)) | (i == 3 ? 0x80 : 0)) }
        default:
            for i in (0..<8).reversed() { out.append(UInt8(truncatingIfNeeded: v >> UInt64(8 * i)) | (i == 7 ? 0xC0 : 0)) }
        }
    }

    public static func read(_ d: Data, at pos: Int) -> (UInt64, Int)? {
        guard pos < d.endIndex else { return nil }
        let first = d[pos]
        let len = 1 << Int(first >> 6)
        guard d.endIndex - pos >= len else { return nil }
        var v = UInt64(first & 0x3F)
        for i in 1..<len { v = (v << 8) | UInt64(d[pos + i]) }
        return (v, len)
    }
}
