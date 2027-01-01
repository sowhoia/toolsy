import SwiftUI

/// Keep the picker, the search field and any undo in reach as a long list scrolls underneath.
struct CleanUpBrowser<Content: View>: View {
    let part: CleanUpPart
    let scanning: Bool
    let scan: () -> Void
    let trash: CleanUpTrash
    let undo: () -> Void
    @Binding var issue: String?
    @ViewBuilder let content: Content
    @Environment(PanelState.self) private var panel

    var body: some View {
        ContentHeight(limit: panel.isExpanded ? nil : min(660, panel.maxPageHeight)) {
            browser
        }
        .onChange(of: trash.message) { _, message in if let message { VoiceOver.announce(message) } }
    }

    private var browser: some View {
        VStack(spacing: panel.isExpanded ? 16 : Metrics.tileSpacing) {
            if !panel.isExpanded {
                PageHeader(title: PanelTab.cleanUp.label, showsBack: false, onBack: panel.pop) {
                    EmptyView()
                } accessory: { refresh }
            }
            HStack {
                CleanUpPart.Picker(selection: part)
                if panel.isExpanded { refresh }
            }
            if let issue {
                InlineBanner(issue, kind: .warning, onDismiss: { self.issue = nil })
            }
            if trash.busy || trash.message != nil {
                status
            }
            content.disabled(trash.busy)
        }
        .frame(maxWidth: 1200)
    }

    private var refresh: some View {
        IconButton("arrow.clockwise", label: String(localized: "Scan Again"), action: scan)
            .keyboardShortcut("r", modifiers: .command)
            .disabled(scanning || trash.busy)
            .debugAnchor("cleanup-rescan")
    }

    private var status: some View {
        HStack(spacing: 8) {
            if trash.busy {
                ProgressView().controlSize(.small)
                Text("Working…")
            } else {
                if !trash.failures.isEmpty {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                Text(trash.message ?? "").fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if !trash.failures.isEmpty {
                    GlassButton(String(localized: "Details")) {
                        panel.confirm(ConfirmationRequest(title: trash.message ?? "", details: trash.failures,
                                                          confirmTitle: String(localized: "OK"), cancelTitle: nil))
                    }
                    .debugAnchor("cleanup-failures")
                }
                if trash.canUndo {
                    GlassButton(String(localized: "Undo"), icon: "arrow.uturn.backward", action: undo)
                        .debugAnchor("cleanup-undo")
                } else {
                    RowEndButton(label: String(localized: "Dismiss"), action: trash.dismiss)
                        .debugAnchor("cleanup-dismiss")
                }
            }
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.leading, Metrics.gridTilePadding)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension ToolPageKeys.Key {
    /// While a field is editing it handles its own input, including marked text.
    func search(_ query: inout String) -> Bool {
        guard !inField, modifiers.isSubset(of: [.shift]) else { return false }
        if code == 51, !query.isEmpty { query.removeLast(); return true }
        guard !text.isEmpty, text.unicodeScalars.allSatisfy({
            !CharacterSet.controlCharacters.contains($0) && !(0xf700...0xf8ff).contains($0.value)
        }) else {
            return false
        }
        query += text
        return true
    }

    func step(_ ids: [String], from current: String?) -> String? {
        guard !ids.isEmpty else { return nil }
        let index = current.flatMap(ids.firstIndex)
        let next = code == 126 ? max(0, (index ?? 1) - 1) : min(ids.count - 1, (index ?? -1) + 1)
        return ids[next]
    }
}
