import BureauKit
import BureauPublish
import SwiftUI

extension NoteEditor {
    /// Opens the publish sheet with the note as it is now.
    func publish() {
        guard isEditable, let publishing else { return }
        // What's in the page, down to the last key.
        flush()
        publishDraft = PublishDraft(id, publishing: publishing, library: library)
    }
}

/// The toolbar's Publish….
struct PublishButton: View {
    let editor: NoteEditor

    var body: some View {
        Button { editor.publish() } label: {
            Text("Publish…").fontWeight(.semibold).foregroundStyle(Palette.textButton).padding(.horizontal, 6)
        }
        .help("Publish This Note")
    }
}

struct PublishPresenter: ViewModifier {
    @Bindable var editor: NoteEditor
    let publishing: Publishing

    func body(content: Content) -> some View {
        content
            .onAppear { editor.publishing = publishing }
            .onChange(of: ObjectIdentifier(editor)) { editor.publishing = publishing }
            .sheet(item: $editor.publishDraft) { PublishSheet(draft: $0, publishing: publishing) }
    }
}

private struct PublishSheet: View {
    let draft: PublishDraft
    let publishing: Publishing
    @Environment(\.dismiss) private var dismiss
    @State private var height: CGFloat = 200

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Publish").font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.ink).frame(maxWidth: .infinity).padding(.top, 16)
            ScrollView {
                PublishForm(draft: draft, publishing: publishing)
                    .padding(.horizontal, 20).padding(.vertical, 12)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(height, 520))
            HStack(alignment: .center, spacing: 10) {
                Text(draft.error ?? PublishForm.offlineNote).font(.system(size: 11))
                    .foregroundStyle(draft.error == nil ? Palette.muted : Palette.due).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(draft.actionTitle) { if draft.publish() { dismiss() } }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!draft.canPublish)
            }
            .controlSize(.large)
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 18)
        }
        .frame(width: 460)
        .background(Palette.tray)
    }
}
