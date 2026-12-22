import BureauKit
import SwiftUI

/// The first screen, until this device is connected to a server: scan or paste a setup link, check whose server it is,
/// and, for a link with a setup code, wait for a device that's already set up to approve this one.
struct WelcomeView: View {
    @Environment(AppModel.self) private var app
    @State private var link: SetupLink?
    /// As read: a link holds a token or a setup code, so it's only ever kept here.
    @State private var text = ""
    @State private var name = ""
    @State private var error: String?
    @State private var scanning = false
    @Environment(\.scenePhase) private var phase
    @ScaledMetric(relativeTo: .largeTitle) private var codeSize: CGFloat = 48
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Step: Hashable { case start, confirm, waiting }
    private var step: Step { app.registration != nil ? .waiting : link != nil ? .confirm : .start }

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                Image("Mark").resizable().frame(width: 96, height: 96).accessibilityHidden(true)
                Group {
                    switch step {
                    case .start: start
                    case .confirm: if let link { confirm(link) }
                    case .waiting: if let r = app.registration { waiting(r) }
                    }
                }
                .transition(reduceMotion ? AnyTransition.opacity : AnyTransition.opacity.combined(with: .scale(scale: 0.97)))
            }
            .frame(maxWidth: 420)
            .padding(.horizontal, 28).padding(.vertical, 40)
            .frame(maxWidth: .infinity)
            .containerRelativeFrame(.vertical, alignment: .center) { height, _ in height }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .background(Palette.pane.ignoresSafeArea())
        .animation(Motion.rows(reduce: reduceMotion), value: step)
        .sheet(isPresented: $scanning) { CodeScannerView { read($0) } }
        .onChange(of: app.pendingSetupLink, initial: true) { takeOpened() }
        .onChange(of: phase) { takeOpened() }
        .onChange(of: error) { if let error { AccessibilityNotification.Announcement(error).post() } }
    }

    /// A link opened from outside, in the window in front. Anything can open one, so it never takes the place of one
    /// I'm being asked about or that's waiting for approval.
    private func takeOpened() {
        guard phase == .active, let opened = app.pendingSetupLink else { return }
        app.pendingSetupLink = nil
        switch app.registration {
        case .registering, .waiting: return
        case .failed: startOver()
        case nil: break
        }
        if link == nil { read(opened) } else { error = "Another setup link was opened. To use that one, cancel, then open it again." }
    }

    // MARK: Steps

    private var start: some View {
        VStack(spacing: 24) {
            title("Welcome to Bureau", "Connect \(thisDevice) to your server to begin.")
            VStack(spacing: 12) {
                if CodeScannerView.isSupported {
                    BigButton("Scan Setup Code") { error = nil; scanning = true }
                }
                PasteButton(payloadType: String.self) { strings in
                    Task { @MainActor in read(strings.first ?? "") }
                }
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .tint(CodeScannerView.isSupported ? Color(uiColor: .systemGray) : Palette.blue)
            }
            if let error { Problem(error) }
            Text("On a device that already has Bureau, open Settings › Devices and choose Add a Device. Scan the code it shows, or copy its link and paste it here.")
                .font(.subheadline).foregroundStyle(Palette.muted).multilineTextAlignment(.center)
        }
    }

    private func confirm(_ link: SetupLink) -> some View {
        VStack(spacing: 24) {
            title("Connect to \(Self.host(link))?", "Your to-dos will be kept on this server. Continue only if it’s yours.")
            if case .connection(let c) = link {
                LabeledContent("This device’s name", value: c.deviceName)
                    .padding(16).background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Palette.card))
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Name for \(thisDevice)").font(.subheadline).foregroundStyle(Palette.muted)
                    TextField("Name", text: $name)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .submitLabel(.go).onSubmit(connect)
                        .padding(16).background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Palette.card))
                    Text("Changes you make here are signed with it. Lowercase letters, digits and dashes.")
                        .font(.footnote).foregroundStyle(Palette.muted)
                }
            }
            if let error { Problem(error) }
            VStack(spacing: 12) {
                BigButton("Connect", action: connect)
                Button("Cancel", action: startOver).frame(minHeight: 44)
            }
        }
    }

    @ViewBuilder private func waiting(_ registration: AppModel.Registration) -> some View {
        switch registration {
        case .registering:
            VStack(spacing: 16) { ProgressView(); Text("Asking the server…").foregroundStyle(Palette.muted) }
        case .waiting(let code, let name):
            VStack(spacing: 24) {
                title("Approve “\(name)”", "On the device that’s already set up, open Settings › Devices and approve this one. Check that it shows this code:")
                Text(VerificationCode.display(code))
                    .font(.system(size: codeSize, weight: .semibold, design: .rounded)).monospacedDigit()
                    .minimumScaleFactor(0.5).lineLimit(1)
                    .foregroundStyle(Palette.ink)
                    .accessibilityLabel(VerificationCode.spoken(code))
                HStack(spacing: 10) { ProgressView(); Text("Waiting for approval…").foregroundStyle(Palette.muted) }
                Button("Cancel", action: startOver).frame(minHeight: 44)
            }
        case .failed(let message):
            VStack(spacing: 24) {
                title("\(thisDevice.capitalizedFirst) wasn’t added", message)
                BigButton("Start Again", action: startOver)
            }
        }
    }

    private func title(_ title: String, _ detail: String) -> some View {
        VStack(spacing: 10) {
            Text(title).font(.title.bold()).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
            Text(detail).foregroundStyle(Palette.muted)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Actions

    private func read(_ text: String) {
        do {
            let parsed = try SetupLink.parse(text)
            if case .invitation(let i) = parsed { name = i.suggestedName ?? AppModel.suggestedDeviceName() }
            (self.text, link, error) = (text, parsed, nil)
        } catch {
            (self.text, link, self.error) = ("", nil, String(describing: error))
        }
    }

    private func connect() {
        do {
            try app.connect(link: text, name: name)
            (text, link, error) = ("", nil, nil)
        } catch {
            self.error = AppModel.describe(connecting: error)
        }
    }

    private func startOver() {
        app.cancelRegistration()
        (text, link, error) = ("", nil, nil)
    }

    private static func host(_ link: SetupLink) -> String {
        let url = switch link {
        case .connection(let c): c.serverURL
        case .invitation(let i): i.serverURL
        }
        return url.host() ?? url.absoluteString
    }
}

extension AppModel {
    static func describe(connecting error: Error) -> String {
        switch error {
        case let e as LocalizedError: e.errorDescription ?? "Bureau couldn’t connect."
        case let e as Connection.SetupLinkError: e.description
        default: "Bureau couldn’t save the connection on \(thisDevice)."
        }
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// What went wrong, under what caused it.
struct Problem: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.subheadline).foregroundStyle(Palette.due).multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct BigButton: View {
    let title: String
    let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title).fontWeight(.semibold).frame(maxWidth: .infinity).frame(minHeight: 34)
        }
        .buttonStyle(.glassProminent).controlSize(.large).tint(Palette.blue)
    }
}
