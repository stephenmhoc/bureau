import BureauCore
import BureauKit
import Foundation
import UniformTypeIdentifiers

/// A note to make, or something to add at the end of one, from Siri, Shortcuts or the share sheet.
nonisolated struct NewNote: Sendable {
    var capture: NoteCapture
    /// The note it's added to, or nil for one of its own.
    var target: UUID?
    var place = NotePlace()
    var files: [SharedFile] = []

    var isEmpty: Bool { capture.isEmpty && files.isEmpty }
    private var title: String { capture.title.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Makes the note, or adds the text to the one there. The images and files are left to the other `add`.
    @MainActor @discardableResult func add(to library: Library) throws -> UUID {
        if let target {
            guard isThere(target, library) else { throw ReplicaFailure.notFound }
            guard library.append(capture.markdown(isNew: false), toNote: target) else { throw ReplicaFailure.notSaved }
            return target
        }
        let s = library.snapshot
        guard place.project.map({ s.project($0) != nil }) ?? true, place.area.map({ s.area($0) != nil }) ?? true,
              place.folder.map({ s.folder($0) != nil }) ?? true else { throw ReplicaFailure.notFound }
        guard let id = library.addNote(title, body: capture.markdown(isNew: true), in: place) else { throw ReplicaFailure.notSaved }
        return id
    }

    /// Everything, one file at a time for the sake of memory. All of it is added or none of it.
    @MainActor @discardableResult func add(to library: Library, attaching store: AttachmentStore) async throws -> UUID {
        guard !files.isEmpty else { return try add(to: library) }
        if let target, !isThere(target, library) { throw ReplicaFailure.notFound }
        // Known before anything is made or copied.
        for file in files where file.isTooLarge { throw AttachmentStore.Failure.tooLarge }
        // An attachment belongs to a note, so a new note comes first. It's blank until everything is in: a blank one can be
        // taken back without a trace, and one with words in it would go to the Trash.
        var blank = self
        (blank.files, blank.capture) = ([], NoteCapture())
        let id = try target ?? blank.add(to: library)
        var links: [(id: UUID, markdown: String)] = []
        do {
            for file in files {
                let added = try await file.add(to: id, in: store)
                links.append((added.attachment.id, added.markdown))
            }
            let markdown = links.map(\.markdown)
            guard library.append(capture.markdown(isNew: target == nil, files: markdown), toNote: id) else { throw ReplicaFailure.notSaved }
            if target == nil, !title.isEmpty { try library.store.perform(.set(["title": .string(title)]), on: RecordRef(.note, id)) }
        } catch {
            for link in links { library.takeBack(RecordRef(.attachment, link.id)) }
            if target == nil { library.takeBack(RecordRef(.note, id)) }
            throw error
        }
        return id
    }

    /// Asked of the store: an extension's library shows no notes.
    @MainActor private func isThere(_ id: UUID, _ library: Library) -> Bool {
        (try? library.store.record(RecordRef(.note, id)))?.deleted == false
    }
}

/// An image or file another app handed over, copied to this process's temporary folder.
nonisolated struct SharedFile: Identifiable, Hashable, Sendable {
    let url: URL
    let type: UTType
    var id: URL { url }
    var name: String { url.lastPathComponent }
    var isImage: Bool { type.conforms(to: .image) }

    fileprivate var isTooLarge: Bool {
        (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0 > (isImage ? 200 << 20 : Blob.maxPlainBytes)
    }

    /// Read as it's needed rather than all at once: a photo can be larger than an extension's memory.
    @MainActor fileprivate func add(to note: UUID, in store: AttachmentStore) async throws -> (attachment: Attachment, markdown: String) {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        if isImage {
            // One that can't be drawn, as an SVG can't, is still a file.
            do { return try await store.addImage(data, to: note) } catch AttachmentStore.Failure.notAnImage {}
        }
        return try await store.addFile(data, name: name, mime: type.preferredMIMEType.flatMap { $0.hasPrefix("image/") ? nil : $0 } ?? "application/octet-stream", to: note)
    }
}
