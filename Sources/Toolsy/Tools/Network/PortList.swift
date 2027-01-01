import SwiftUI

/// Borrow the Processes page's samples while either the page or the tile is in view. The simulated page never
/// subscribes, including when another view already has samples.
struct PortObserver: View {
    @Environment(NetworkModel.self) private var model
    @Environment(ProcessMonitor.self) private var monitor

    var body: some View {
        if model.canSample && !model.isSimulated {
            ProcessSampleObserver(onSample: model.inspect)
                .onAppear { monitor.start(for: .memory) }
                .onDisappear {
                    monitor.stop(for: .memory)
                    model.stopInspecting()
                }
        }
    }
}

struct PortList: View {
    @Environment(NetworkModel.self) private var model
    @Environment(PanelState.self) private var panel
    @State private var query = ""
    @State private var selection: PortBinding.ID?
    @FocusState private var searching: Bool

    private var rows: [ListeningPort] { model.ports?.filter { $0.matches(query) } ?? [] }

    var body: some View {
        let matches = rows
        Tile(padding: Metrics.gridTilePadding) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    NetworkHeading(title: String(localized: "Listening TCP ports"), symbol: ToolKind.ports.symbol)
                    Spacer()
                    if let ports = model.ports {
                        Text(verbatim: String(ports.count)).font(.tileTitle.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                if let ports = model.ports {
                    if !ports.isEmpty || !query.isEmpty {
                        ProgramSearchField(query: $query, prompt: String(localized: "Search by port or program"))
                            .focused($searching)
                            .debugAnchor("network-search")
                        if matches.isEmpty {
                            EmptyState(String(localized: "Nothing found"), symbol: "magnifyingglass",
                                       actionTitle: String(localized: "Clear the search")) { query = "" }
                        } else {
                            LazyVStack(spacing: 4) {
                                ForEach(matches) { port in
                                    PortRow(port: port, selected: selection == port.id)
                                        .id(port.anchor)
                                }
                            }
                        }
                    } else {
                        Text("No programs are listening for TCP connections.").font(.rowLabel).foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(0..<3, id: \.self) { PlaceholderRow(index: $0) }
                }
            }
        }
        .id("network-ports")
        .debugAnchor("network-ports")
        .onChange(of: query) {
            selection = query.isEmpty ? nil : rows.first?.id
            if !query.isEmpty { panel.scrollTarget = "network-ports" }
        }
        .background { ToolPageKeys(panel: panel, page: .network, escape: escape, press: press) }
    }

    private func escape() -> Bool {
        if !query.isEmpty { query = ""; return true }
        if selection != nil { selection = nil; return true }
        if !panel.isExpanded { panel.pop(); return true }
        return false
    }

    static func returnTarget(in rows: [ListeningPort], selection: PortBinding.ID?, inField: Bool) -> ListeningPort? {
        guard let selection else { return inField ? rows.first : nil }
        return rows.first { $0.id == selection }
    }

    private func press(_ key: ToolPageKeys.Key) -> Bool {
        guard key.modifiers.subtracting(.shift).isEmpty else { return false }
        let rows = rows
        switch key.code {
        case 125, 126:
            guard !rows.isEmpty else { return false }
            let index = rows.firstIndex { $0.id == selection }
            let next = key.code == 125 ? (index ?? -1) + 1 : (index ?? rows.count) - 1
            let port = rows[min(max(next, 0), rows.count - 1)]
            selection = port.id
            panel.revealTarget = port.anchor
        case 36, 76:
            guard let port = Self.returnTarget(in: rows, selection: selection, inField: key.inField) else { return false }
            model.open(port)
        default:
            guard !key.inField, key.text.first?.isLetter == true || key.text.first?.isNumber == true else { return false }
            query += key.text
            searching = true
        }
        return true
    }
}

private extension ListeningPort {
    var anchor: String { "network-port-\(number)-\(id.process.pid)" }
}

private struct PortRow: View {
    let port: ListeningPort
    let selected: Bool

    @Environment(NetworkModel.self) private var model
    @Environment(PanelState.self) private var panel
    @Environment(ProcessMonitor.self) private var monitor
    @Environment(ProcessControl.self) private var control
    @Environment(OverloadGuard.self) private var overload

    var body: some View {
        let copied = model.copied == port.anchor
        HStack(spacing: 6) {
            Button { model.open(port) } label: {
                HStack(spacing: 6) {
                    Text(verbatim: String(port.number)).font(.rowValue.weight(.semibold)).frame(width: 40, alignment: .leading)
                    ProgramIcon(image: port.group.icon, role: port.group.role)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(port.group.name).font(.rowLabel.weight(.medium)).lineLimit(1).truncationMode(.middle)
                        if let service = port.service {
                            Text(service).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
                        }
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: 4) {
                        Image(systemName: port.binding.localOnly ? "lock" : "network")
                        Text(port.scope)
                    }
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).fixedSize()
                }
                .frame(height: 38)
                .contentShape(.rect)
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityLabel(port.group.name)
            .accessibilityValue([String(port.number), port.service, port.scope].compactMap { $0 }.joined(separator: ", "))
            .accessibilityHint(String(localized: "Open in browser"))
            .help(port.group.name + "\n" + String(localized: "Open \(port.address) in browser"))
            .debugAnchor("network-open-\(port.number)")
            action(copied ? "checkmark" : "doc.on.doc", copied ? String(localized: "Copied") : String(localized: "Copy address")) {
                model.copy(port.address, from: port.anchor)
            }
            .debugAnchor("network-port-copy-\(port.number)")
            action("list.bullet.rectangle", String(localized: "Show in Processes")) { model.show(port) }
                .debugAnchor("network-show-\(port.number)")
            if let ending = port.ending {
                let label = ending == .quit ? String(localized: "Quit “\(port.group.name)”…") : String(localized: "Stop “\(port.group.name)”…")
                RowEndButton(label: label) {
                    model.stop(port, actions: ProgramActions(monitor: monitor, control: control, overload: overload, panel: panel))
                }
                .debugAnchor("network-stop-\(port.number)")
            } else {
                Color.clear.frame(width: RowEndButton.size)
            }
        }
        .background {
            if selected { Color.clear.cellSurface(isSelected: true).padding(.horizontal, -7) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func action(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                .frame(width: 20, height: 22).contentShape(.rect)
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityLabel(title).help(title)
    }
}
