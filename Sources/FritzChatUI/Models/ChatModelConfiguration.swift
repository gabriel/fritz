import FritzChatCore
import SwiftUI

public struct ChatModelConfiguration<PickerContent: View, Extra: View>: View {
    private let efforts: [ChatReasoningEffort]
    private let defaultEffort: ChatReasoningEffort?
    @Binding private var selectedEffort: ChatReasoningEffort
    private let hasExtraOptions: Bool
    private let picker: PickerContent
    private let extra: Extra

    public init(efforts: [ChatReasoningEffort], defaultEffort: ChatReasoningEffort?,
                selectedEffort: Binding<ChatReasoningEffort>, hasExtraOptions: Bool = false,
                @ViewBuilder picker: () -> PickerContent,
                @ViewBuilder extra: () -> Extra = { EmptyView() }) {
        self.efforts = efforts
        self.defaultEffort = defaultEffort
        self._selectedEffort = selectedEffort
        self.hasExtraOptions = hasExtraOptions
        self.picker = picker()
        self.extra = extra()
    }

    public var body: some View {
        VStack(spacing: 0) {
            picker
            if !efforts.isEmpty || hasExtraOptions {
                Divider()
                HStack(spacing: 12) {
                    if efforts.count == 1 {
                        Text("Thinking · \(selectedEffort.displayName) only")
                    } else if !efforts.isEmpty {
                        Picker("Thinking", selection: $selectedEffort) {
                            ForEach(efforts) { effort in
                                Text(effort.displayName + (effort == defaultEffort ? " (default)" : "")).tag(effort)
                            }
                        }
                        .fixedSize()
                    }
                    Spacer(minLength: 0)
                    extra
                }
                .padding(12)
            }
        }
        .frame(width: 440)
        .background(Color(nsColor: .textBackgroundColor))
    }
}
