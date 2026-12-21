import AppKit
import ApplicationServices
import Synchronization

/// How each app is asked for its item in front. The apps here must match the sandbox's list of apps Bureau may send
/// Apple Events to: `com.apple.security.temporary-exception.apple-events` in project.yml.
nonisolated enum AutofillSource: Equatable {
    case safari, chromium, mail, finder
    /// Its focused window, through Accessibility.
    case window

    init(bundleID: String) {
        switch bundleID {
        case "com.apple.Safari", "com.apple.SafariTechnologyPreview": self = .safari
        case "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary", "org.chromium.Chromium",
             "com.microsoft.edgemac", "com.brave.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera": self = .chromium
        case "com.apple.mail": self = .mail
        case "com.apple.finder": self = .finder
        default: self = .window
        }
    }
}

/// Reads properties from one running app with Apple Events. Tests answer from a dictionary instead.
nonisolated protocol AppleEventChannel {
    var consent: AppleEventConsent { get }
    /// Has macOS ask me whether Bureau may read from this app, without waiting for the answer.
    func askForConsent()
    /// The value of an object specifier (`ScriptObject`); throws when the app refuses, has no such thing or is too slow.
    func get(_ object: NSAppleEventDescriptor) throws -> NSAppleEventDescriptor
}

nonisolated enum AppleEventConsent { case allowed, refused, notAsked, unavailable }

/// Object specifiers built as data. There is no AppleScript source anywhere, so nothing an app says can end up in it.
nonisolated enum ScriptObject {
    static func property(_ code: String, of container: NSAppleEventDescriptor = .null()) -> NSAppleEventDescriptor? {
        specifier(want: "prop", form: "prop", data: NSAppleEventDescriptor(typeCode: fourCC(code)), from: container)
    }

    static var frontWindow: NSAppleEventDescriptor? {
        specifier(want: "cwin", form: "indx", data: NSAppleEventDescriptor(int32: 1), from: .null())
    }

    private static func specifier(want: String, form: String, data: NSAppleEventDescriptor, from container: NSAppleEventDescriptor) -> NSAppleEventDescriptor? {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(NSAppleEventDescriptor(typeCode: fourCC(want)), forKeyword: fourCC("want"))
        record.setDescriptor(NSAppleEventDescriptor(enumCode: fourCC(form)), forKeyword: fourCC("form"))
        record.setDescriptor(data, forKeyword: fourCC("seld"))
        record.setDescriptor(container, forKeyword: fourCC("from"))
        return record.coerce(toDescriptorType: fourCC("obj "))
    }

    static func fourCC(_ s: String) -> FourCharCode { s.utf8.reduce(0) { $0 << 8 | FourCharCode($1) } }
}

/// What each app is asked for, and what its answers mean.
nonisolated struct ScriptedReader {
    let source: AutofillSource
    let app: FrontApp
    let channel: any AppleEventChannel
    let deadline: ContinuousClock.Instant

    /// How many of the selected messages or files get a link.
    static let maxItems = 20

    func read() -> AutofillResult {
        switch channel.consent {
        case .allowed: break
        case .refused: return .refused(app: app.name)
        case .notAsked:
            // Too late to say why macOS is asking: Quick Entry has already opened.
            guard deadline > .now else { return .nothing }
            channel.askForConsent()
            return .asking(app: app.name)
        case .unavailable: return .nothing
        }
        switch source {
        // Safari's scripting doesn't say whether a window is private, so its private windows are read too.
        case .safari: return page(tab: "cTab", url: "pURL")
        case .chromium:
            // Anything but a plain "normal", no answer included, is taken as private.
            guard let window = ScriptObject.frontWindow, let mode = text("mode", of: window) else { return .nothing }
            return mode == "normal" ? page(tab: "acTa", url: "URL ") : .privateWindow
        case .mail:
            return selection("slct", title: "subj") { text("meid", of: $0).flatMap(AutofillText.messageLink) }
        case .finder:
            return selection("sele", title: "pnam") { text("pURL", of: $0) }
        case .window: return .nothing
        }
    }

    private func page(tab: String, url: String) -> AutofillResult {
        guard let window = ScriptObject.frontWindow, let tab = ScriptObject.property(tab, of: window),
              let link = text(url, of: tab).flatMap(AutofillText.link) else { return .nothing }
        return result(title: text("pnam", of: tab), links: [link])
    }

    /// Called after the first selected item, with a link to each.
    private func selection(_ property: String, title: String, link: (NSAppleEventDescriptor) -> String?) -> AutofillResult {
        guard let object = ScriptObject.property(property), let answer = try? channel.get(object) else { return .nothing }
        let items = Self.items(answer)
        guard let first = items.first else { return .nothing }
        let name = text(title, of: first)
        var links: [String?] = []
        for item in items {
            // Some of a long selection is better than nothing at all.
            if !links.isEmpty, deadline - .now < .milliseconds(300) { break }
            links.append(link(item))
        }
        return result(title: name, links: links)
    }

    private func result(title: String?, links: [String?]) -> AutofillResult {
        CapturedItem(title: title, links: links).map(AutofillResult.captured) ?? .nothing
    }

    private func text(_ property: String, of object: NSAppleEventDescriptor) -> String? {
        ScriptObject.property(property, of: object).flatMap { try? channel.get($0) }?.stringValue
    }

    private static func items(_ answer: NSAppleEventDescriptor) -> [NSAppleEventDescriptor] {
        if answer.descriptorType == ScriptObject.fourCC("obj ") { return [answer] }
        guard answer.descriptorType == ScriptObject.fourCC("list"), answer.numberOfItems > 0 else { return [] }
        return (1...min(answer.numberOfItems, maxItems)).compactMap { answer.atIndex($0) }
    }
}

/// What Accessibility says about a window of an app Bureau has no script for.
nonisolated enum WindowItem {
    /// Browsers without scripting name their private windows in the title, in English at least.
    private static let privateMarks = ["private browsing", "incognito", "inprivate", "private window"]

    static func result(title: String?, document: String?) -> AutofillResult {
        if let title, privateMarks.contains(where: { title.localizedCaseInsensitiveContains($0) }) { return .privateWindow }
        return CapturedItem(title: title, links: [document]).map(AutofillResult.captured) ?? .nothing
    }
}

/// The real thing: Apple Events to the app in front, or Accessibility where Bureau already has it.
nonisolated struct SystemItemReader: FrontItemReading {
    func read(_ app: FrontApp, deadline: ContinuousClock.Instant) -> AutofillResult {
        let source = AutofillSource(bundleID: app.bundleID)
        if source == .window { return window(of: app) }
        return ScriptedReader(source: source, app: app, channel: SystemAppleEvents(app: app, deadline: deadline), deadline: deadline).read()
    }

    /// Never asks for Accessibility: it's a lot to grant for a title.
    private func window(of app: FrontApp) -> AutofillResult {
        guard AXIsProcessTrusted() else { return .nothing }
        let element = AXUIElementCreateApplication(app.pid)
        AXUIElementSetMessagingTimeout(element, 0.3)
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXFocusedWindowAttribute as CFString, &window) == .success,
              let window, CFGetTypeID(window) == AXUIElementGetTypeID() else { return .nothing }
        let focused = window as! AXUIElement
        AXUIElementSetMessagingTimeout(focused, 0.3)
        func string(_ attribute: String) -> String? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(focused, attribute as CFString, &value) == .success ? value as? String : nil
        }
        return WindowItem.result(title: string(kAXTitleAttribute), document: string(kAXDocumentAttribute))
    }
}

private nonisolated struct SystemAppleEvents: AppleEventChannel {
    let app: FrontApp
    let deadline: ContinuousClock.Instant

    /// Apps macOS is asking about right now, so pressing the shortcut again doesn't queue another question.
    private static let asking = Mutex<Set<String>>([])

    /// By process, so an app that has just quit isn't launched again.
    private var target: NSAppleEventDescriptor { NSAppleEventDescriptor(processIdentifier: app.pid) }

    var consent: AppleEventConsent {
        switch Self.permission(target, ask: false) {
        case noErr: .allowed
        case OSStatus(errAEEventNotPermitted): .refused
        case OSStatus(errAEEventWouldRequireUserConsent): .notAsked
        default: .unavailable
        }
    }

    func askForConsent() {
        let app = app
        guard Self.asking.withLock({ $0.insert(app.bundleID).inserted }) else { return }
        // Returns only once I've answered.
        DispatchQueue.global(qos: .userInitiated).async {
            _ = Self.permission(NSAppleEventDescriptor(processIdentifier: app.pid), ask: true)
            Self.asking.withLock { _ = $0.remove(app.bundleID) }
        }
    }

    private static func permission(_ target: NSAppleEventDescriptor, ask: Bool) -> OSStatus {
        // The address points inside `target`, which must outlive the call.
        withExtendedLifetime(target) {
            guard let address = target.aeDesc else { return OSStatus(procNotFound) }
            return AEDeterminePermissionToAutomateTarget(address, AEEventClass(kAECoreSuite), AEEventID(kAEGetData), ask)
        }
    }

    private struct NoAnswer: Error {}

    func get(_ object: NSAppleEventDescriptor) throws -> NSAppleEventDescriptor {
        let left = deadline - .now
        guard left > .zero else { throw NoAnswer() }
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kAECoreSuite), eventID: AEEventID(kAEGetData), targetDescriptor: target,
                                           returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(object, forKeyword: keyDirectObject)
        let options: NSAppleEventDescriptor.SendOptions = [.waitForReply, .neverInteract, .init(rawValue: UInt(kAEDoNotPromptForUserConsent))]
        let seconds = Double(left.components.seconds) + Double(left.components.attoseconds) / 1e18
        let reply = try event.sendEvent(options: options, timeout: seconds)
        guard (reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value ?? 0) == 0,
              let value = reply.paramDescriptor(forKeyword: keyDirectObject) else { throw NoAnswer() }
        return value
    }
}
