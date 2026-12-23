import BureauKit
import BureauPublish
import SwiftUI

/// The publish sheet on the iPhone and iPad, as in the mockup: where to, what to know first, and one button.
struct PublishSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var draft: PublishDraft?
    /// The form's and the footer's, so the sheet is as tall as what's in it.
    @State private var formHeight: CGFloat = 330
    @State private var footerHeight: CGFloat = 110
    private let note: UUID
    private let library: Library
    /// Closes the sheet and opens the note's History.
    private let showHistory: () -> Void

    #if DEBUG
    /// `-BureauSamplePublishOptions YES`.
    private static let startsWithOptions = UserDefaults.standard.bool(forKey: "BureauSamplePublishOptions")
    #else
    private static let startsWithOptions = false
    #endif

    init(note: UUID, library: Library, showHistory: @escaping () -> Void) { (self.note, self.library, self.showHistory) = (note, library, showHistory) }

    var body: some View {
        NavigationStack {
            ScrollView {
                if let draft {
                    PublishForm(draft: draft, publishing: app.publishing, showHistory: showHistory, showsOptions: Self.startsWithOptions).padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 16)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { formHeight = $0 }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) {
                if let draft { footer(draft).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footerHeight = $0 } }
            }
            .navigationTitle("Publish").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
            .background(Palette.tray)
        }
        // 64 for the title bar.
        .presentationDetents([.height(formHeight + footerHeight + 64), .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Palette.tray)
        .onAppear {
            guard draft == nil else { return }
            // What goes out is the note as saved.
            library.saveNotes()
            draft = PublishDraft(note, publishing: app.publishing, library: library)
        }
        // Deleted on another device meanwhile.
        .onChange(of: library.snapshot.note(note) == nil, initial: true) { _, gone in if gone { dismiss() } }
    }

    private func footer(_ draft: PublishDraft) -> some View {
        VStack(spacing: 10) {
            Button { if draft.publish() { dismiss() } } label: {
                Text(draft.actionTitle).font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.glassProminent).buttonBorderShape(.capsule).tint(Palette.blue)
            .disabled(!draft.canPublish)
            Text(draft.error ?? PublishForm.offlineNote).font(.footnote)
                .foregroundStyle(draft.error == nil ? Palette.muted : Palette.due).multilineTextAlignment(.center)
        }
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 6)
        .background { LinearGradient(colors: [Palette.tray.opacity(0), Palette.tray, Palette.tray], startPoint: .top, endPoint: .bottom).ignoresSafeArea() }
    }
}

/// Publish… beside the note's other buttons, where the window is wide enough.
struct PublishPill: View {
    let action: () -> Void

    var body: some View {
        GlassPill(action: action) { Text("Publish…").fontWeight(.semibold).foregroundStyle(Palette.textButton) }
    }
}
