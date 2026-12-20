import UserNotifications

/// Fills in a Needs you notification. The push carries only an item id and placeholder text;
/// M3 fetches the item through a sealed request here so Apple never sees it, falling back to
/// "Something needs you". Never log the notification's content.
final class NotificationService: UNNotificationServiceExtension {
    override func didReceive(
        _ request: UNNotificationRequest,
        withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        contentHandler(request.content)
    }

    override func serviceExtensionTimeWillExpire() {}
}
