import SwiftUI

struct HotKeysSection: View {
    @Environment(HotKeys.self) private var keys
    @Environment(PanelState.self) private var panel
    @State private var layout = 0
    @State private var expanded = false

    var body: some View {
        SectionGroup(String(localized: "Shortcuts"), isExpanded: $expanded) {
            if keys.canSuggest {
                GlassButton(String(localized: "Use the suggested keys"), icon: "keyboard", fillsWidth: true, action: keys.suggest)
                    .help(String(localized: "Fills only empty shortcuts. Your own keys stay as they are."))
                    .debugAnchor("keys-suggest")
            }
            if keys.recording == nil, keys.movedTo == nil, let message = keys.message {
                Text(message).font(.callout).foregroundStyle(StatusLevel.warn.color).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(HotKeyAction.allCases, id: \.self) { action in
                recorder(action)
            }
        }
        .debugAnchor("keys-section")
        .onAppear { expanded = panel.isExpanded || !keys.refused.isEmpty }
        .onReceive(NotificationCenter.default.publisher(for: NSTextInputContext.keyboardSelectionDidChangeNotification)) { _ in
            layout &+= 1
        }
        .background {
            if keys.recording != nil {
                ToolPageKeys(panel: panel, page: .settings, escape: {
                    keys.receive(code: 53, flags: [])
                }, press: { event in
                    keys.receive(code: event.code, flags: event.modifiers)
                })
            }
        }
        .onChange(of: expanded) { if !expanded { keys.record(nil) } }
        .onChange(of: panel.isSearching) { if panel.isSearching { keys.record(nil) } }
        .onChange(of: panel.isPresented) { if !panel.isPresented { keys.record(nil) } }
        .onDisappear { keys.record(nil) }
        if let error = keys.error { InlineBanner(error) }
    }

    private func recorder(_ action: HotKeyAction) -> some View {
        let active = keys.recording == action
        let caps = keys.bindings[action]?.caps ?? []
        let unavailable = keys.refused.contains(action)
        let prompt = active ? String(localized: "Press keys…") : String(localized: "Record")
        return VStack(alignment: .leading, spacing: 5) {
            Button { keys.record(active ? nil : action) } label: {
                HStack(spacing: 8) {
                    ControlLabel(action.title, icon: action.symbol)
                    Spacer(minLength: 0)
                    if unavailable {
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(StatusLevel.warn.color)
                    }
                    if active || caps.isEmpty {
                        Text(prompt)
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 10)
                            .frame(height: 24)
                            .onTile(.choice(active))
                            .background(active ? Color.ink : Color.ink.opacity(0.065), in: .capsule)
                    } else {
                        HStack(spacing: 3) {
                            ForEach(caps.indices, id: \.self) { index in Text(verbatim: caps[index]).shortcutLabel() }
                        }
                        .id(layout)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityLabel(action.title)
            .accessibilityValue(active || caps.isEmpty ? prompt : caps.joined())
            .debugAnchor("record:\(action.rawValue)")
            if keys.movedTo == action, let message = keys.message {
                Text(message).font(.caption).fixedSize(horizontal: false, vertical: true)
            } else if active || unavailable {
                Text(active ? keys.message ?? String(localized: "Esc cancels. Delete clears the shortcut.")
                     : String(localized: "Shortcut unavailable. Record another."))
                    .font(.caption)
                    .foregroundStyle(active && keys.message == nil ? Color.secondary : StatusLevel.warn.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
