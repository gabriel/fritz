import AppKit
import SwiftUI

/// An inline search field for views where the window toolbar belongs to the host.
public struct FritzSearchField: NSViewRepresentable {
    private let prompt: String
    @Binding private var text: String

    public init(_ prompt: String, text: Binding<String>) {
        self.prompt = prompt
        _text = text
    }

    public func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    public func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = prompt
        field.setAccessibilityLabel(prompt)
        field.sendsSearchStringImmediately = true
        field.target = context.coordinator
        field.action = #selector(Coordinator.search(_:))
        return field
    }

    public func updateNSView(_ field: NSSearchField, context: Context) {
        if field.stringValue != text { field.stringValue = text }
    }

    @MainActor public final class Coordinator: NSObject {
        @Binding private var text: String

        init(text: Binding<String>) { _text = text }

        @objc func search(_ sender: NSSearchField) { text = sender.stringValue }
    }
}
