import BureauKit
import UIKit
import os

/// Gives the server this device's push token, so it can say when an agent needs me and hint that there's something to sync.
/// iOS hands the token out anew at each launch, and it's never kept here.
@MainActor
final class PushRegistration {
    private let app: AppModel
    private var token: String?
    /// The server that may have a token of this device's, from this launch or one before.
    private var last: Connection?
    /// What the server has, from this launch.
    private var sent: (request: NoticeTokenRequest, connection: Connection)?
    private var sending: Task<Void, Never>?
    private var hasAsked = false
    private static let log = Logger(subsystem: "com.merimerimeri.bureau", category: "push")

    init(app: AppModel) { self.app = app }

    /// After anything it depends on may have changed: the connection, the switch in Settings, or whether iOS lets me be told.
    /// - Returns: once the server has it, or couldn't be reached. The next call tries again.
    func refresh() async {
        guard let connection = app.connection else { return leave() }
        last = connection
        if !hasAsked {
            hasAsked = true
            UIApplication.shared.registerForRemoteNotifications()
        }
        while let sending { await sending.value }
        guard let token, app.connection?.token == connection.token else { return }
        let request = NoticeTokenRequest(token: token, environment: Self.environment, alerts: AgentNotices.isOn && app.reminders.permission == .allowed)
        if let sent, sent.request == request, sent.connection.token == connection.token { return }
        let task = Task {
            defer { sending = nil }
            do {
                try await connection.client().setNoticeToken(request)
                sent = (request, connection)
            } catch SealedClient.Failure.server(status: 404, _) {
                sent = (request, connection)   // a server from before this
            } catch { Self.log.notice("couldn't give the server this device's push token") }
        }
        sending = task
        await task.value
    }

    func registered(_ data: Data) async {
        token = data.map { String(format: "%02x", $0) }.joined()
        await refresh()
    }

    /// Without a network, for one. The next time the app comes on screen it asks again.
    func failed() { hasAsked = false }

    /// Disconnected: no more pushes, whether or not the server hears of it.
    private func leave() {
        guard hasAsked else { return }
        UIApplication.shared.unregisterForRemoteNotifications()
        (hasAsked, token) = (false, nil)
        guard let was = last else { return }
        (sent, last) = (nil, nil)
        Task { [sending] in
            // One on its way would put it back.
            await sending?.value
            sent = nil
            _ = try? await was.client().setNoticeToken(.init(token: nil, environment: Self.environment, alerts: false))
        }
    }

    /// Which of Apple's services this build's tokens are for, from the profile Xcode puts in a development build. TestFlight
    /// and the App Store leave none in, and use the real one.
    static let environment: PushEnvironment = {
        #if targetEnvironment(simulator)
        .sandbox
        #else
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"), let data = try? Data(contentsOf: url) else { return .production }
        return environment(profile: data)
        #endif
    }()

    /// A signed envelope around a property list, which is in it as plain text.
    static func environment(profile: Data) -> PushEnvironment {
        guard let start = profile.range(of: Data("<plist".utf8)), let end = profile.range(of: Data("</plist>".utf8), in: start.lowerBound..<profile.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: profile[start.lowerBound..<end.upperBound], format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any] else { return .production }
        return entitlements["aps-environment"] as? String == "development" ? .sandbox : .production
    }
}

/// UIKit's word on pushes, which SwiftUI has none for.
final class AppDelegate: NSObject, UIApplicationDelegate {
    /// Made in the app's init, before this.
    static weak var system: SystemIntegration?

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Self.system?.registeredForPush(deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        Self.system?.registeredForPush(nil)
    }

    /// A silent one: something changed, or a notification here no longer stands.
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        await Self.system?.hinted() == true ? .newData : .noData
    }
}
