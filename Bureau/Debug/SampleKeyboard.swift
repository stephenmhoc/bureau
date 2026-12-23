#if DEBUG
import ObjectiveC
import UIKit

/// A keyboard that stays connected, for UI tests with `-BureauSampleKeyboard YES`. XCTest connects one for each key it types and
/// disconnects it at once, and then UIKit takes the keyboard focus away from whatever had it: sometimes before the key arrives,
/// always before the next. A person's stays, and so does their focus.
@MainActor
enum SampleKeyboard {
    static func connect() {
        let here: @convention(block) (AnyObject) -> Bool = { _ in true }, changed: @convention(block) (AnyObject) -> Void = { _ in }
        for (name, body) in [("_isHardwareKeyboardAvailable", here as Any), ("_hardwareKeyboardAvailabilityChanged", changed as Any)] {
            if let method = class_getInstanceMethod(UIDevice.self, NSSelectorFromString(name)) { method_setImplementation(method, imp_implementationWithBlock(body)) }
        }
    }
}
#endif
