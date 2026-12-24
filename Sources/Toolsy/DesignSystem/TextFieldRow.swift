import SwiftUI

/// A single-line text field that reports its text when committed with Return or by leaving
/// the field: the `input` control of a mod.
struct TextFieldRow: View {
    private let label: String?
    private let icon: String?
    private let placeholder: String
    private let value: String
    private let onCommit: (String) -> Void

    init(_ label: String? = nil, icon: String? = nil, placeholder: String = "", value: String,
         onCommit: @escaping (String) -> Void) {
        self.label = label
        self.icon = icon
        self.placeholder = placeholder
        self.value = value
        self.onCommit = onCommit
    }

    @State private var draft: String?
    @FocusState private var isFocused: Bool
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 10) {
            if let label {
                ControlLabel(label, icon: icon)
                    .layoutPriority(1)
                    .accessibilityHidden(true)
            }
            TextField(placeholder, text: Binding(get: { draft ?? value }, set: { draft = $0 }))
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($isFocused)
                .onSubmit(commit)
                .padding(.horizontal, 10)
                .frame(height: Metrics.controlHeight)
                .background {
                    // A field is a well in the glass, where buttons are raised pieces of it.
                    RoundedRectangle(cornerRadius: Metrics.innerRadius, style: .continuous)
                        .fill(Color.primary.opacity(isFocused ? 0.05 : isHovered ? 0.08 : 0.06)
                            .shadow(.inner(color: .black.opacity(0.14), radius: 1.2, y: 0.8)))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: Metrics.innerRadius, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(isFocused ? 0.9 : 0), lineWidth: 1.5)
                }
                .onHover { isHovered = $0 }
                .opacity(isEnabled ? 1 : 0.45)
                .accessibilityLabel(label ?? placeholder)
        }
        .animation(Motion.fade, value: isFocused)
        .onChange(of: isFocused) { _, focused in
            if !focused { commit() }
        }
        // Closing the panel or leaving the page while typing keeps what was typed.
        .onDisappear(perform: commit)
    }

    private func commit() {
        guard let draft else { return }
        self.draft = nil
        if draft != value { onCommit(draft) }
    }
}
