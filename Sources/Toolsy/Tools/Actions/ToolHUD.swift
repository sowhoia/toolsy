import SwiftUI

/// One non-activating window even when a key is pressed several times in quick succession.
enum ToolHUD {
    private static var panel: NSPanel?
    private static var dismissal: Task<Void, Never>?

    static func dismiss() {
        dismissal?.cancel()
        dismissal = nil
        panel?.orderOut(nil)
        panel = nil
    }

    static func show(_ text: String, symbol: String) {
        VoiceOver.announce(text)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        dismissal?.cancel()
        let window = panel ?? NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                      backing: .buffered, defer: false)
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        window.hidesOnDeactivate = false
        window.ignoresMouseEvents = true
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = true
        let view = NSHostingView(rootView: Word(text: text, symbol: symbol))
        window.contentView = view
        let size = view.fittingSize
        let frame = screen.visibleFrame
        let origin = CGPoint(x: frame.midX - size.width / 2, y: frame.minY + frame.height * 0.16)
        window.setFrame(NSRect(origin: origin, size: size).integral, display: true)
        window.orderFrontRegardless()
        panel = window
        dismissal = Task {
            do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
            guard !Task.isCancelled else { return }
            dismiss()
        }
    }

    struct Word: View {
        let text: String
        let symbol: String

        var body: some View {
            HStack(spacing: 12) {
                SymbolImage(symbol, renderingMode: .monochrome)
                    .font(.system(size: 20, weight: .semibold))
                Text(text).font(.system(size: 16, weight: .semibold))
                    .frame(maxWidth: 380, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .fixedSize()
            .foregroundStyle(Color.ink)
            .padding(.horizontal, 22)
            .padding(.vertical, 17)
            .panelGlass(radius: Metrics.tileRadius)
            .padding(4)
        }
    }
}
