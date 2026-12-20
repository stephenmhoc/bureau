import CryptoKit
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
}
