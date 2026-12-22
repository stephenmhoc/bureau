#if DEBUG
import BureauKit
import Foundation

extension SampleData {
    /// The sample to-dos in the app group, where the widgets and the share sheet find them too. See `SharedSample`.
    static func sharedLibrary() -> Library? {
        let d = UserDefaults.standard
        guard Replica.group != nil else { return nil }
        if d.object(forKey: "BureauSampleShared") != nil {
            SharedSample.remove()
            guard d.bool(forKey: "BureauSampleShared") else { return nil }
        }
        d.register(defaults: ["BureauSampleNotify": true])
        if let store = SharedSample.store() { return Library(store: store) }
        guard let store = SharedSample.make() else { return nil }
        let library = Library(store: store)
        fill(library)
        // A reminder to answer soon: `-BureauSampleRemindIn 30`.
        let seconds = d.integer(forKey: "BureauSampleRemindIn")
        if seconds > 0 {
            library.addTodo("Call the plumber", at: .today(evening: false),
                            fields: ["reminder": .string(Date.now.addingTimeInterval(Double(seconds)).ISO8601Format())])
        }
        markSynced(library)
        return library
    }
}
#endif
