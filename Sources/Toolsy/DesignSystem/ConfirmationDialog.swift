import SwiftUI

/// The card of an in-panel confirmation. Present it with `PanelState.confirm(_:)`; the panel
/// dims the page behind it, Return confirms and Esc cancels.
struct ConfirmationDialog: View {
    let request: ConfirmationRequest
    let onConfirm: () -> Void
    let onCancel: () -> Void
    @Environment(PanelState.self) private var panel

    var body: some View {
        // Long commands and signature changes can fill the panel. Keep both decisions in reach.
        VStack(alignment: .leading, spacing: 16) {
            ScrollView { information }
                .frame(maxHeight: panel.isExpanded ? 440 : max(0, panel.maxPageHeight - 96))
                .fixedSize(horizontal: false, vertical: true)
                .scrollBounceBehavior(.basedOnSize)
            if request.isProgress {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            } else {
                buttons
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panelGlass(radius: Metrics.tileRadius)
        .overlay { GlassRim(shape: RoundedRectangle(cornerRadius: Metrics.tileRadius, style: .continuous), intensity: 0.8) }
        .shadow(color: .black.opacity(0.18), radius: 18, y: 8)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    private var information: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if let icon = request.icon {
                    IconBadge(icon, tint: request.iconTint, size: 32)
                } else if request.isDestructive {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.red)
                        .accessibilityHidden(true)
                }
                Text(request.title)
                    .font(.system(size: 19, weight: .bold))
                    .tracking(-0.3)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            if let message = request.message {
                Text(message)
                    .font(.rowLabel)
                    .lineSpacing(3)
                    .foregroundStyle(Color.primary.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if let warning = request.warning {
                Hairline()
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityLabel(String(localized: "Warning"))
                    Text(warning)
                        .font(.system(size: 12, weight: .medium))
                        .lineSpacing(1.5)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            if !request.details.isEmpty {
                Hairline()
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(request.details.enumerated()), id: \.offset) { _, detail in
                        Text(detail)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(Color.primary.opacity(0.85))
                            .lineSpacing(1)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            if let cancelTitle = request.cancelTitle {
                GlassButton(cancelTitle, fillsWidth: true, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .debugAnchor("dialog-cancel")
            }
            GlassButton(request.confirmTitle, kind: .prominent, tint: request.isDestructive ? .destructive : .ink,
                        fillsWidth: true, action: onConfirm)
                .keyboardShortcut(.defaultAction)
                .debugAnchor("dialog-confirm")
        }
        .padding(.top, 2)
    }
}
