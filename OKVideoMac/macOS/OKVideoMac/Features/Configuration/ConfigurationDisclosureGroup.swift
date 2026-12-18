import SwiftUI

/// macOS DisclosureGroup only toggles from its small chevron by default.
/// Give the title and trailing space a button while retaining the native
/// disclosure control, expanded state, and keyboard/accessibility behavior.
struct ConfigurationDisclosureGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    @State private var isExpanded = false

    init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded, content: content) {
            Button {
                isExpanded.toggle()
            } label: {
                Text(title)
                    .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}
