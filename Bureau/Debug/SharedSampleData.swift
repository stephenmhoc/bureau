#if DEBUG
import BureauKit

extension SampleData {
    /// The sample to-dos in the app group, where the widgets and the share sheet find them too: `-BureauSampleShared YES`.
    static func sharedLibrary() -> Library? {
        guard Replica.group != nil, let store = SharedSample.make() else { return library() }
        let library = Library(store: store)
        fill(library)
        markSynced(library)
        return library
    }
}
#endif
