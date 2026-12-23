import Crypto
import Foundation

public extension UUID {
    /// A name-based UUID in the style of RFC 9562 version 5: the SHA-1 of `namespace` and `name`, with the version
    /// and variant bits set. Every device derives the same id from the same inputs, so records that more than one
    /// device may make on its own (a repeating to-do's next copy) end up as one record rather than duplicates.
    static func derived(from namespace: UUID, _ name: String) -> UUID {
        var data = withUnsafeBytes(of: namespace.uuid) { Data($0) }
        data.append(Data(name.utf8))
        var bytes = Array(Insecure.SHA1.hash(data: data).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50   // version 5
        bytes[8] = (bytes[8] & 0x3F) | 0x80   // RFC 9562 variant
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// One dated like any other new record's id (version 7), with the rest worked out from `namespace` and `name`.
    static func derived(from namespace: UUID, _ name: String, at date: Date) -> UUID {
        let hash = derived(from: namespace, name).uuid
        let ms = UInt64(max(0, date.timeIntervalSince1970 * 1000))
        func time(_ shift: UInt64) -> UInt8 { UInt8(truncatingIfNeeded: ms >> shift) }
        return UUID(uuid: (time(40), time(32), time(24), time(16), time(8), time(0), (hash.6 & 0x0F) | 0x70, hash.7,
                           hash.8, hash.9, hash.10, hash.11, hash.12, hash.13, hash.14, hash.15))
    }
}
