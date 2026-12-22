import BureauKit
import SwiftUI

extension EnvironmentValues {
    /// Links a card's chips to the pickers that open from them.
    @Entry var editorNamespace: Namespace.ID?
}

/// Shows the picker the screen asked for: a sheet in a narrow window, a popover pointing at the chip or the to-do's
/// row in a wide one. Also saves what's being typed when the app leaves the front, and keeps the open card up to date.
struct EditorPresenter: ViewModifier {
    @Bindable var model: ScreenModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Namespace private var namespace
    @State private var window: CGRect = .zero

    func body(content: Content) -> some View {
        let wide = sizeClass == .regular
        content
            .environment(\.editorNamespace, namespace)
            .background {
                // The whole window: the keyboard goes when a picker opens.
                Color.clear.ignoresSafeArea(.keyboard)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { window = $0 }
            }
            .sheet(item: request(!wide)) { request in
                picker(request, inPopover: false)
                    .modifier(GrowsFromChip(source: growsFromChip(request) ? request.kind : nil, namespace: namespace))
            }
            .popover(item: request(wide), attachmentAnchor: .rect(.rect(anchor)),
                     arrowEdge: anchor.midY < window.height / 2 ? .top : .bottom) { request in
                picker(request, inPopover: true)
            }
            .onAppear { DraftBackup.recoverAtLaunch(into: model.library) }
            .onChange(of: scenePhase) { _, phase in
                if phase == .inactive { model.flushEdits(); model.draft?.backUp() }
                if phase == .background { model.saveEdits() }
            }
            .onChange(of: model.card.flatMap { model.library.snapshot.todo($0.id) }) { model.followLibrary() }
    }

    private func picker(_ request: EditorRequest, inPopover: Bool) -> some View {
        EditorPicker(request: request, model: model, inPopover: inPopover)
            .environment(model.library)
            .onDisappear { model.pickerClosed(request) }
    }

    private func request(_ here: Bool) -> Binding<EditorRequest?> {
        Binding(get: { here ? model.editor : nil }, set: { if here { model.editor = $0 } })
    }

    private func growsFromChip(_ r: EditorRequest) -> Bool { !r.isDraft && r.todos == model.openTodo.map { [$0] } }

    /// What the popover points at, in this view: the chip pressed, the open card, the first of the rows on screen, or
    /// failing those the selection bar.
    private var anchor: CGRect {
        var frame: CGRect?
        if let r = model.editor {
            if r.isDraft || growsFromChip(r) { frame = model.cardFrames[r.kind] ?? model.cardFrames[nil] }
            else { frame = r.todos.lazy.compactMap { model.rowFrames[$0] }.first { window.intersects($0) } }
        }
        let visible = frame?.intersection(window) ?? .null
        let f = visible.isNull || visible.isEmpty ? CGRect(x: window.midX - 1, y: window.maxY - 70, width: 2, height: 2) : visible
        return f.offsetBy(dx: -window.minX, dy: -window.minY)
    }
}

private struct GrowsFromChip: ViewModifier {
    let source: EditorRequest.Kind?
    let namespace: Namespace.ID
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if let source, !reduceMotion { content.navigationTransition(.zoom(sourceID: source, in: namespace)) } else { content }
    }
}

private struct EditorSource: ViewModifier {
    let kind: EditorRequest.Kind?
    let model: ScreenModel
    @Environment(\.editorNamespace) private var namespace

    func body(content: Content) -> some View {
        let measured = content.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.cardFrames[kind] = $0 }
        if let kind, let namespace { measured.matchedTransitionSource(id: kind, in: namespace) { $0.clipShape(.rect(cornerRadius: 16)) } } else { measured }
    }
}

extension View {
    /// Where a picker for the open card points to and grows from: a chip, or (nil) the card itself.
    func editorSource(_ kind: EditorRequest.Kind?, _ model: ScreenModel) -> some View { modifier(EditorSource(kind: kind, model: model)) }
}

extension ScreenModel {
    /// The cursor goes back to where it was before the picker.
    fileprivate func pickerClosed(_ request: EditorRequest) {
        guard editor == nil else { return }
        let card: (any CardEditing)? = request.isDraft ? draft : request.todos == openTodo.map { [$0] } ? self.card : nil
        guard let card, let field = card.focusAfterPicker else { return }
        card.focusAfterPicker = nil
        card.focus = field
    }
}

private struct EditorPicker: View {
    let request: EditorRequest
    let model: ScreenModel
    let inPopover: Bool

    var body: some View {
        switch request.kind {
        case .when: WhenPicker(request: request, model: model, inPopover: inPopover)
        case .deadline: DeadlinePicker(request: request, model: model, inPopover: inPopover)
        case .move: MovePicker(request: request, model: model, inPopover: inPopover)
        case .tags: TagPicker(request: request, model: model, inPopover: inPopover)
        case .repeatRule: RepeatPicker(request: request, model: model, inPopover: inPopover)
        }
    }
}
