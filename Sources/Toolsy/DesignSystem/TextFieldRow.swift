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

    @Environment(\.colorSchemeContrast) private var contrast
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
            TextField(placeholder, text: Binding(get: { draft ?? value }, set: { draft = $0 }), prompt: Text(verbatim: ""))
                .textFieldStyle(.plain)
                .placeholder(placeholder, shown: (draft ?? value).isEmpty)
                .tint(.ink)
                .font(.system(size: 13))
                .focused($isFocused)
                .onSubmit(commit)
                .padding(.horizontal, 10)
                .frame(height: Metrics.controlHeight)
                .background {
                    // A field is a well in the glass, where buttons are raised pieces of it.
                    RoundedRectangle(cornerRadius: Metrics.innerRadius, style: .continuous)
                        .fill(Color.ink.opacity(isHovered && isEnabled ? 0.105 : 0.065))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: Metrics.innerRadius, style: .continuous)
                        .strokeBorder(Color.ink.opacity(isFocused ? 0.85 : contrast == .increased ? 0.5 : 0.1), lineWidth: isFocused ? 1.5 : 1)
                }
                .onHover { isHovered = $0 }
                .opacity(isEnabled ? 1 : 0.45)
                .accessibilityLabel(label ?? placeholder)
        }
        .animation(Motion.fade, value: isFocused)
        .animation(Motion.fade, value: isHovered)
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

extension View {
    /// What an empty field is for. The system's own prompt is dimmed below what can be read on glass.
    func placeholder(_ text: String, shown: Bool) -> some View {
        modifier(Placeholder(text: text, isShown: shown))
    }
}

private struct Placeholder: ViewModifier {
    let text: String
    let isShown: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content.background(alignment: .leading) {
            if isShown {
                Text(verbatim: text)
                    .foregroundStyle(Color.ink.opacity(contrast == .increased ? 0.85 : 0.6))
                    .lineLimit(1)
                    .accessibilityHidden(true)
            }
        }
    }
}
