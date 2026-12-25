import BureauKit
import Foundation

/// What the iPhone app and its extensions share, the notification extension too, which needs nothing else of `Replica`.
nonisolated enum AppGroup {
    /// When this build is signed for it. Unsigned test builds aren't, and keep to their own container.
    static let id: String? = {
        guard let id = Bundle.main.object(forInfoDictionaryKey: "BureauAppGroup") as? String, !id.isEmpty,
              FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) != nil else { return nil }
        return id
    }()

    /// The connection, which the extensions need to know whose replica to open and to send what they change. iOS
    /// treats the app group as a Keychain access group, so sharing it needs no other entitlement.
    static let keychain = ConnectionKeychain(service: "com.merimerimeri.bureau.connection", accessGroup: id)

    static var defaults: UserDefaults { id.flatMap { UserDefaults(suiteName: $0) } ?? .standard }
}
