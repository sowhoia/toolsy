import SwiftUI

/// The picker owns its search so it can open over a filtered clipboard window without disturbing the list there.
@Observable
final class ClipboardPopup {
    let model: ClipboardModel
    var query = "" { didSet { selection = nil; preview = nil } }
    var selection: UUID?
    var preview: UUID?
    var showTip = false
    @ObservationIgnored private(set) var window: GlassPanel?
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var lostKey: NSObjectProtocol?
    @ObservationIgnored private var pointer = CGPoint.zero
    @ObservationIgnored private var bounds = CGRect.zero

    init(model: ClipboardModel) {
        model.poll()
        self.model = model
    }

    func escape() {
        if preview != nil { preview = nil }
        else if !query.isEmpty { query = "" }
        else { dismiss() }
    }

    var entries: [ClipEntry] {
        guard model.enabled else { return [] }
        let words = query.split(whereSeparator: \.isWhitespace)
        return model.history.quick.filter { $0.contains(words) }
    }

    static func frame(size: CGSize, at pointer: CGPoint, in bounds: CGRect) -> CGRect {
        let width = min(size.width, bounds.width), height = min(size.height, bounds.height)
        let x = min(max(bounds.minX, pointer.x - 24), bounds.maxX - width)
        let y = min(max(bounds.minY, pointer.y - height + 4), bounds.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    func show() {
        if model.isSimulated {
            guard let screen = NSScreen.screens.first else { dismiss(); return }
            bounds = screen.visibleFrame
            pointer = CGPoint(x: bounds.midX - 150, y: bounds.midY + 210)
        } else {
            pointer = NSEvent.mouseLocation
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main else {
                dismiss()
                return
            }
            bounds = screen.visibleFrame
        }
        let window = GlassPanel()
        self.window = window
        let content = ClipboardPicker(picker: self, width: min(340, bounds.width - 2 * Metrics.panelInset),
                                      maxHeight: bounds.height - 2 * Metrics.panelInset)
        let host = PanelHostingView(rootView: content.environment(model))
        host.sizingOptions = []
        window.contentView = host
        resize(host.fittingSize)
        window.orderFrontRegardless()
        guard !model.isSimulated else { return }
        window.makeKey()
        installMonitors(window)
    }

    func resize(_ size: CGSize) {
        guard let window, size.width > 0, size.height > 0 else { return }
        let frame = Self.frame(size: size, at: pointer, in: bounds)
        if window.frame != frame { window.setFrame(frame, display: true) }
    }

    private func installMonitors(_ window: NSWindow) {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let outside = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }) { monitors.append(outside) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: clicks.union(.keyDown), handler: { [weak self] event in
            // AppKit raises an exception when a click is asked for its key.
            let number = event.windowNumber, down = event.type == .keyDown
            let code = down ? event.keyCode : 0, text = down ? event.characters ?? "" : ""
            let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
            let handled = MainActor.assumeIsolated {
                guard let self, let window = self.window else { return false }
                if number != window.windowNumber {
                    if !down { self.dismiss() }
                    return false
                }
                guard down, (window.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
                if code == 53 { self.escape(); return true }
                let key = ToolPageKeys.Key(code: code, modifiers: flags, text: text, inField: window.firstResponder is NSTextView)
                return self.model.press(key, in: self) { window.selectNextKeyView(nil) }
            }
            return handled ? nil : event
        }) { monitors.append(local) }
        lostKey = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window,
                                                         queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }
    }

    func dismiss() {
        if model.popup === self { model.togglePopup() }
    }

    func close() {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors.removeAll()
        if let lostKey { NotificationCenter.default.removeObserver(lostKey) }
        lostKey = nil
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
    }
}

private struct ClipboardPicker: View {
    @Bindable var picker: ClipboardPopup
    let width: CGFloat
    let maxHeight: CGFloat
    @FocusState private var searching: Bool
    @Environment(ClipboardModel.self) private var model

    var body: some View {
        let entries = picker.entries
        let selected = entries.first(where: { $0.id == picker.selection }) ?? entries.first
        VStack(spacing: 8) {
            if model.isLoading {
                ProgressView().controlSize(.small).padding()
            } else if model.unreadable {
                InlineBanner(String(localized: "Can’t read clipboard history. Your files are unchanged. Check the folder or update Toolsy."),
                             action: .init(title: String(localized: "Retry"), perform: model.start))
            } else if !model.enabled {
                VStack(spacing: 10) {
                    Label(String(localized: "Clipboard history"), systemImage: "doc.on.clipboard").font(.headline)
                    Text("macOS may ask for clipboard access.").font(.caption).foregroundStyle(.secondary)
                    GlassButton(String(localized: "Keep what I copy"), kind: .prominent) { model.setEnabled(true) }
                        .keyboardShortcut(.defaultAction)
                }
                .padding(.vertical, 12)
            } else if let id = picker.preview, let entry = entries.first(where: { $0.id == id }) {
                ClipPreview(entry: entry, picker: picker, back: picker.escape)
                    .frame(height: min(390, maxHeight - 2 * Metrics.panelPadding))
                if let error = model.error { InlineBanner(error, onDismiss: { model.error = nil }) }
            } else {
                HStack(spacing: 8) {
                    ProgramSearchField(query: $picker.query, prompt: String(localized: "Search clipboard"))
                        .focused($searching)
                        .onSubmit { if let selected { model.copy(selected, fromPopup: true) } }
                        .onAppear {
                            searching = !model.isSimulated
                            if !model.history.settings.pasteDirectly, model.history.settings.showedPasteTip != true {
                                picker.showTip = true
                                model.markPasteTipShown()
                            }
                        }
                    if model.pauseLabel == nil {
                        IconMenu("pause", label: String(localized: "Pause history")) { ClipPauseMenu() }
                    }
                }
                ClipStatus()
                if let error = model.error ?? model.saveError {
                    InlineBanner(error, onDismiss: { model.error = nil })
                }
                if model.denied || model.needsAccessibility {
                    let message = model.denied ? String(localized: "Allow Toolsy in Privacy & Security, Paste from Other Apps.")
                        : String(localized: "Allow Toolsy in Accessibility to paste directly. For now, items are copied.")
                    InlineBanner(message, kind: .warning, action: .init(title: String(localized: "Open System Settings")) {
                        picker.dismiss()
                        model.settings(accessibility: !model.denied)
                    })
                }
                if !entries.isEmpty {
                    list(entries, selection: selected?.id)
                } else if !model.denied {
                    Text(picker.query.isEmpty ? String(localized: "Waiting for your first copy") : String(localized: "Nothing found"))
                        .font(.rowLabel).foregroundStyle(.secondary).padding(.vertical, 14)
                }
                if model.removed != nil {
                    GlassButton(String(localized: "Undo"), icon: "arrow.uturn.backward", action: model.undoDelete)
                } else if picker.showTip {
                    Button {
                        picker.showTip = false
                        model.setDirectPaste(true)
                    } label: {
                        HStack(spacing: 5) {
                            Text("Enable direct paste").fontWeight(.semibold)
                            Text("Needs Accessibility access").foregroundStyle(.secondary)
                        }
                        .font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.88)
                        .padding(.vertical, 4).frame(maxWidth: .infinity)
                    }.buttonStyle(RowButtonStyle())
                }
                if let selected {
                    HStack(spacing: 8) {
                        Text(model.pastes ? String(localized: "↩ Paste") : String(localized: "↩ Copy"))
                        if selected.payload.string != nil { Text("⇧↩ Plain text") }
                        Spacer(minLength: 0)
                        Button { picker.selection = selected.id; picker.preview = selected.id } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "eye")
                                Text(verbatim: "⌘Y")
                            }.padding(.horizontal, 5).frame(height: 21)
                        }
                        .buttonStyle(RowButtonStyle())
                        .accessibilityLabel(String(localized: "Show preview"))
                    }
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    .padding(.leading, 8).padding(.trailing, 2)
                }
            }
        }
        .padding(Metrics.panelPadding)
        .frame(width: width)
        .foregroundStyle(Color.ink)
        .panelGlass(radius: Metrics.tileRadius)
        .clipShape(.rect(cornerRadius: Metrics.tileRadius))
        .padding(Metrics.panelInset)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { picker.resize($0) }
    }

    private func list(_ entries: [ClipEntry], selection: UUID?) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        Button {
                            let plain = NSApp.currentEvent?.modifierFlags.contains(.option) == true
                            model.copy(entry, as: plain ? entry.payload.string : nil, fromPopup: true)
                        } label: {
                            HStack(spacing: 9) {
                                ClipMark(entry: entry, size: 20)
                                if entry.record.snippet != nil {
                                    Image(systemName: ClipKind.snippets.symbol).font(.caption2).accessibilityLabel(ClipKind.snippets.name)
                                }
                                if entry.record.pinned {
                                    Image(systemName: "pin.fill").font(.caption2).accessibilityLabel(String(localized: "Pinned"))
                                }
                                Text(verbatim: entry.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                                Spacer(minLength: 0)
                                Color.clear.frame(width: 22)
                            }
                            .padding(.horizontal, 10).frame(height: 36).contentShape(.rect)
                        }
                        .buttonStyle(WorkspaceRowStyle(selected: selection == entry.id))
                        .accessibilityAddTraits(selection == entry.id ? .isSelected : [])
                        .modifier(ClipRowShortcut(index: index, selected: selection == entry.id) {
                            picker.selection = entry.id
                            picker.preview = entry.id
                        })
                        .id(entry.id)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .onAppear { if let selection { reader.scrollTo(selection) } }
            .onChange(of: selection) { _, id in if let id { reader.scrollTo(id) } }
        }
        .frame(height: min(max(36, maxHeight - 180), CGFloat(min(9, entries.count)) * 36))
    }
}
