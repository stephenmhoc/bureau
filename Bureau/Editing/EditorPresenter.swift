import BureauKit
import SwiftUI

/// Shows the picker the screen asked for.
struct EditorPresenter: ViewModifier {
    @Bindable var model: ScreenModel
    var onScreen: Bool

    func body(content: Content) -> some View {
        content.sheet(item: $model.editor) { request in
            Text("\(request.todos.count)").presentationDetents([.medium])
        }
    }
}
