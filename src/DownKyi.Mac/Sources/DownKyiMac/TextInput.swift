import AppKit
import SwiftUI

extension View {
    func editableField<Field: Hashable>(_ focus: FocusState<Field?>.Binding, as field: Field,
                                       suggestions: Bool = false) -> some View {
        focused(focus, equals: field)
            .onExitCommand { focus.wrappedValue = nil }
            .autocorrectionDisabled(!suggestions)
            .modifier(TextPrediction(disabled: !suggestions, focused: focus.wrappedValue == field))
    }
}

private struct TextPrediction: ViewModifier {
    let disabled: Bool
    let focused: Bool
    @State private var restore: (() -> Void)?

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: NSControl.textDidBeginEditingNotification)) { note in
                guard disabled, focused, restore == nil, #available(macOS 14, *),
                      let field = note.object as? NSTextField,
                      let editor = field.currentEditor() as? NSTextView else { return }
                let previous = editor.inlinePredictionType
                editor.inlinePredictionType = .no
                restore = { [weak editor] in editor?.inlinePredictionType = previous }
            }
            .onChange(of: focused) { focused in
                if !focused { restorePrediction() }
            }
            .onDisappear { restorePrediction() }
    }

    private func restorePrediction() {
        restore?()
        restore = nil
    }
}
