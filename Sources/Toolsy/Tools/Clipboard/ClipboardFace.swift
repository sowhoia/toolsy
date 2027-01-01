import SwiftUI

struct ClipboardFace: View {
    let span: TileSpan
    var isLive = false
    @Environment(ClipboardModel.self) private var model
    @Environment(PanelState.self) private var panel

    private var narrow: Bool { span.columns == 1 }
    private var high: Bool { span.rows > 1 }
    private var capacity: Int { high ? (narrow ? 3 : 4) : (narrow ? 1 : 2) }

    var body: some View {
        let entries = model.history.entries
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                if !narrow {
                    SymbolImage(ToolKind.clipboard.symbol).font(.system(size: 12, weight: .medium))
                }
                Text(ToolKind.clipboard.name).font(.tileTitle).lineLimit(1).minimumScaleFactor(0.84)
                Spacer(minLength: 0)
                if model.denied || model.unreadable || model.saveError != nil {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                } else if !narrow, model.enabled {
                    Text(entries.count.formatted()).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            if let label = model.pauseLabel {
                if high, !entries.isEmpty {
                    recent(entries, limit: capacity - 1)
                    Hairline().allowsHitTesting(false)
                }
                Spacer(minLength: 3)
                Text(label).font(.system(size: narrow ? 11 : 12, weight: .medium))
                    .monospacedDigit().lineLimit(2).minimumScaleFactor(0.8).foregroundStyle(.secondary)
                    .allowsHitTesting(false)
                if isLive {
                    Button(action: model.resume) {
                        Text("Resume").font(.system(size: 12, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading).contentShape(.rect)
                    }
                    .buttonStyle(RowButtonStyle())
                    .debugAnchor("clipboard-tile-resume")
                }
            } else if model.enabled, !entries.isEmpty {
                recent(entries, limit: capacity)
                if high, entries.count < capacity { Spacer(minLength: 0) }
            } else {
                Spacer(minLength: 6)
                if high {
                    SymbolImage(model.enabled ? "doc.on.doc" : "lock.doc")
                        .font(.system(size: narrow ? 22 : 34, weight: .medium))
                        .foregroundStyle(.secondary)
                        .allowsHitTesting(false)
                    Spacer(minLength: 5)
                }
                if !model.enabled, !model.unreadable {
                    if high, !narrow {
                        Text("macOS may ask for clipboard access.").font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.bottom, 9).allowsHitTesting(false)
                    }
                    if high, !narrow, isLive {
                        GlassButton(String(localized: "Keep what I copy"), kind: .prominent) { model.setEnabled(true) }
                            .debugAnchor("clipboard-tile-enable")
                    } else if isLive {
                        Button(action: enable) { enableLabel }
                            .buttonStyle(RowButtonStyle())
                            .debugAnchor("clipboard-tile-enable")
                    } else { enableLabel }
                } else {
                    Text(model.denied || model.unreadable ? String(localized: "Check access") : String(localized: "Nothing copied yet"))
                        .font(.rowLabel).foregroundStyle(.secondary).lineLimit(2).allowsHitTesting(false)
                }
            }
        }
        .padding(Metrics.gridTilePadding)
        .frame(maxWidth: .infinity, minHeight: span.minHeight, maxHeight: .infinity, alignment: .topLeading)
        .multilineTextAlignment(.leading)
    }

    private var enableLabel: some View {
        HStack(spacing: 4) {
            Text("Keep what I copy").font(.tileTitle).lineLimit(2).minimumScaleFactor(0.88)
            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
        }
        .contentShape(.rect)
    }

    private func enable() {
        panel.confirm(ConfirmationRequest(title: String(localized: "Clipboard history"),
                                          message: String(localized: "macOS may ask for clipboard access."),
                                          icon: ToolKind.clipboard.symbol, confirmTitle: String(localized: "Keep what I copy")) {
            model.setEnabled(true)
        })
    }

    @ViewBuilder
    private func recent(_ entries: [ClipEntry], limit: Int) -> some View {
        Spacer(minLength: 4)
        ForEach(Array(entries.prefix(limit).enumerated()), id: \.element.id) { index, entry in
            if high, index > 0 { Hairline().allowsHitTesting(false) }
            if isLive {
                Button { model.copy(entry) } label: { row(entry) }
                    .buttonStyle(RowButtonStyle())
                    .accessibilityLabel(entry.title)
                    .accessibilityHint(model.pastes ? String(localized: "Paste") : String(localized: "Copy"))
                    .debugAnchor("clipboard-tile:\(index)")
            } else {
                row(entry).allowsHitTesting(false)
            }
        }
    }

    private func row(_ entry: ClipEntry) -> some View {
        let copied = model.copied == entry.id
        return HStack(spacing: narrow ? 5 : 9) {
            if copied {
                Image(systemName: "checkmark").font(.system(size: 12, weight: .bold))
            } else if !narrow || entry.kind != .text {
                ClipMark(entry: entry, size: high && !narrow ? 22 : 16)
            }
            Text(verbatim: copied ? String(localized: "Copied") : entry.title)
                .font(.system(size: narrow ? 12 : 13, weight: .medium))
                .lineLimit(narrow ? 2 : 1)
            Spacer(minLength: 0)
            if span.columns > 2 {
                Text(verbatim: entry.record.source.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(height: high ? (narrow ? 49 : 38) : (narrow ? 43 : 26))
        .contentShape(.rect)
    }
}
