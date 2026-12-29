import BureauCore
import BureauEngine
import BureauKit
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// What to call this device in a sentence: "this Mac", "this iPhone", "this iPad".
@MainActor var thisDevice: String {
    #if os(macOS)
    "this Mac"
    #else
    UIDevice.current.userInterfaceIdiom == .pad ? "this iPad" : "this iPhone"
    #endif
}

/// One line of sync status, for Settings and the sidebar's footer.
struct SyncStatusLabel: View {
    let status: SyncStatus

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            Label {
                Text(status.text(now: context.date))
            } icon: {
                Circle().fill(color).frame(width: 7, height: 7)
            }
        }
    }

    private var color: Color {
        switch status.phase {
        case .idle where status.rejectedCount > 0, .syncing where status.rejectedCount > 0: .orange
        case .idle: status.lastSynced == nil ? .secondary : .green
        case .syncing: .blue
        case .offline: .orange
        case .unauthorized, .updateRequired: .red
        }
    }
}

extension SyncStatus {
    @MainActor func text(now: Date) -> String {
        let refused = rejectedCount == 0 ? nil : rejectedCount == 1 ? "1 change didn't sync" : "\(rejectedCount) changes didn't sync"
        switch phase {
        case .idle, .syncing:
            if let refused { return refused }
            if phase == .syncing { return "Syncing…" }
            guard let last = lastSynced else { return "Not synced yet" }
            if now.timeIntervalSince(last) < 60 { return "Synced just now" }
            return "Synced " + last.formatted(.relative(presentation: .named))
        case .offline:
            if let refused { return "Offline, " + refused }
            return switch unconfirmed {
            case 0: "Offline"
            case 1: "Offline, 1 change waiting"
            default: "Offline, \(unconfirmed) changes waiting"
            }
        case .unauthorized: return "The server no longer accepts \(thisDevice)"
        case .updateRequired: return "Update Bureau to keep syncing"
        }
    }

    /// What disconnecting and erasing would lose: changes, and images and files, that are only here.
    static func erasingLoses(changes: Int, files: Int) -> String {
        let parts = [changes == 0 ? nil : changes == 1 ? "1 change" : "\(changes) changes",
                     files == 0 ? nil : files == 1 ? "1 image or file" : "\(files) images and files"].compactMap(\.self)
        guard !parts.isEmpty else { return "Everything is on the server. You can connect again with a new setup link." }
        return changes + files == 1 ? "\(parts[0]) hasn't reached the server. Erasing loses it."
            : "\(parts.joined(separator: " and ")) haven't reached the server. Erasing loses them."
    }
}

/// Asks before an area or project goes to the Trash with what's in it, the same on every device. An area can go alone.
struct DeleteListAlert: ViewModifier {
    let library: Library
    @Binding var deleting: RecordRef?
    let delete: (RecordRef, _ keepingContents: Bool) -> Void

    func body(content: Content) -> some View {
        let question = deleting.flatMap(library.questionBeforeDeleting)
        // Emptied elsewhere while it was asked: there's less to say, and still a question.
        content.alert(question?.title ?? "Delete it?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { ref in
            Button("Delete", role: .destructive) { deleting = nil; delete(ref, false) }
            if keeps(ref) { Button("Delete, Keep What’s in It") { deleting = nil; delete(ref, true) } }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: { ref in
            Text((question?.message ?? "There’s nothing in it any more.") + (keeps(ref) ? " " + kept(ref) : ""))
        }
    }

    /// A project always goes whole.
    private func keeps(_ ref: RecordRef) -> Bool {
        let hasPlace = ref.type == .folder ? library.syncsInbox || library.snapshot.folder(ref.id)?.place.isInbox == false : ref.type == .area && library.syncsInbox
        return hasPlace && library.questionBeforeDeleting(ref) != nil
    }

    private func kept(_ ref: RecordRef) -> String {
        guard ref.type == .folder else { return "Or keep it: to-dos and notes move to the Inbox, and projects and folders stay in the sidebar." }
        let s = library.snapshot, place = s.folder(ref.id)?.place ?? NotePlace()
        return place.isInbox ? "Or keep it: notes move to the Inbox, and folders stay in the sidebar." : "Or keep it: it moves to “\(place.list.title(in: s))”."
    }
}

extension RejectedChange {
    /// What was refused: “New to-do: “Buy milk””.
    var heading: String { title.map { "\(summary): “\($0)”" } ?? summary }

    private var summary: String {
        let thing = switch record.type {
        case .todo: "to-do"
        case .note: "note"
        case .project: "project"
        case .area: "area"
        case .folder: "folder"
        case .heading: "heading"
        case .attachment: "attachment"
        case .link: "link"
        case .agent: "agent"
        case .device: "device"
        case .session: "session"
        case .settings: "settings"
        }
        let aThing = ("aeiou".contains(thing.first!) ? "an " : "a ") + thing
        return switch kind {
        case .create: "New \(thing)"
        case .set: "Change to \(aThing)"
        case .delete: "Deleting \(aThing)"
        case .restore: "Restoring \(aThing)"
        case .purge: "Deleting \(aThing) for good"
        case .noteEdit: "Edit to a note"
        case .review: "Review of a note's changes"
        case .undoSession: "Undo"
        }
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
