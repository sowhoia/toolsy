import AppKit
import SwiftUI

private extension ProtectionModel {
    var status: String {
        if stopping { return String(localized: "Stopping…") }
        if activity == .inspecting { return String(localized: "Checking ClamAV…") }
        if activity == .updating { return String(localized: "Updating signatures…") }
        if activity == .checkingMac { return String(localized: "Checking macOS…") }
        switch engine {
        case .unchecked: return String(localized: "ClamAV hasn’t been checked")
        case .isolated: return String(localized: "Scanner off in test mode")
        case .missing: return String(localized: "ClamAV not found")
        case .failed: return String(localized: "Can’t read the ClamAV version")
        case .available(let version):
            guard let published = version.published else { return String(localized: "Signatures unavailable") }
            if published > .now { return String(localized: "Check the signature date") }
            return canScan ? String(localized: "ClamAV ready") : String(localized: "Signatures need updating")
        }
    }

    var detail: String {
        switch engine {
        case .unchecked:
            return String(localized: "Refresh to check the scanner and its local database.")
        case .isolated:
            return String(localized: "ClamAV, signature updates and macOS checks are unavailable in the test workspace.")
        case .missing:
            return String(localized: "File scans require ClamAV. Toolsy looks for the official package or a Homebrew installation. You can still check macOS below.")
        case .failed:
            return String(localized: "Check your ClamAV installation, then refresh.")
        case .available(let version):
            guard let database = version.database, let date = version.published else {
                return String(localized: "ClamAV \(version.engine) needs a readable daily signature database.")
            }
            let time = date.formatted(date: .abbreviated, time: .shortened)
            return String(localized: "ClamAV \(version.engine) with database \(database) from \(time)")
        }
    }
}

private extension ProtectionReport {
    var status: String {
        if stopped { return String(localized: "Scan stopped") }
        if ended == nil { return String(localized: "Scanning…") }
        if scanned == 0 { return String(localized: "No files scanned") }
        if !complete { return String(localized: "Incomplete scan") }
        return findings.count > 0 ? String(localized: "Review detections") : String(localized: "No detections in scanned files")
    }

    var description: String {
        let scopeName = switch scope {
        case .quick: String(localized: "Quick scan")
        case .selection: String(localized: "Selected files and folders")
        case .home: String(localized: "Home folder")
        }
        let time = (ended ?? started).formatted(date: .numeric, time: .shortened)
        return String(localized: "\(scopeName) at \(time)")
    }
}

struct ProtectionSummary: View {
    @Environment(ProtectionModel.self) private var model
    @Environment(PanelState.self) private var panel

    var body: some View {
        TimelineView(.everyMinute) { _ in
            VStack(alignment: .leading, spacing: 10) {
                Button { panel.select(.protection) } label: {
                    summary
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                        .accessibilityElement(children: .combine)
                }
                .buttonStyle(RowButtonStyle())
                if model.report == nil, !model.isBusy, !model.isIsolated {
                    if model.canScan {
                        GlassButton(String(localized: "Quick scan"), icon: "bolt") {
                            model.scan(.quick)
                            panel.select(.protection)
                        }
                        .help(String(localized: "Downloads, Desktop and your LaunchAgents folder."))
                        .debugAnchor("overview-quick-scan")
                    } else if !model.isSimulated && model.checkedAt == nil {
                        GlassButton(String(localized: "Check macOS"), icon: "shield") {
                            model.checkMac()
                            panel.select(.protection)
                        }
                        .debugAnchor("overview-check-mac")
                    }
                }
            }
        }
        .font(.rowLabel)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            switch model.engine {
            case .unchecked, .missing, .failed: model.refresh()
            case .isolated, .available: break
            }
        }
        .debugAnchor("protection-summary")
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let report = model.report {
                if report.findings.count > 0 {
                    Text("Detections: \(report.findings.count)").font(.headline).foregroundStyle(.red)
                }
                Text(report.status).font(.headline)
                if report.ended == nil {
                    Text("Files scanned: \(Int(report.scanned))").monospacedDigit().tickingValue()
                } else {
                    Text(report.description).foregroundStyle(.secondary)
                }
                if !model.canScan { Text(model.status).foregroundStyle(.secondary) }
            } else {
                Text(model.status).font(.headline)
                if let checked = model.checkedAt {
                    let enabled = model.protections.values.filter { $0 == .on }
                    Text("Enabled macOS protections: \(enabled.count) of \(MacProtection.allCases.count)")
                    Text("Checked \(checked.formatted(date: .abbreviated, time: .shortened))")
                        .foregroundStyle(.secondary)
                } else if !model.isIsolated && !model.canScan {
                    Text("Check Gatekeeper, SIP and FileVault.").foregroundStyle(.secondary)
                } else {
                    Text("No scan report").foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct ProtectionPage: View {
    @Environment(ProtectionModel.self) private var model
    @Environment(PanelState.self) private var panel
    @State private var position = ScrollPosition()

    var body: some View {
        // A window can stay open across the signature age limit. Only redraw, never start a scan or an update.
        TimelineView(.everyMinute) { _ in
            page
        }
        .onAppear { model.refresh() }
        .onChange(of: model.report?.ended) {
            if let report = model.report, report.ended != nil {
                let found = String(localized: "Detections: \(report.findings.count)")
                VoiceOver.announce(report.findings.count > 0 ? found + ". " + report.status : report.status)
            }
        }
    }

    private var page: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    engine
                    if let report = model.report {
                        ScanResults(report: report).id(report.started)
                    }
                    let stacked = proxy.size.width < 830
                    let layout = stacked
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
                        : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
                    layout {
                        scans(stacked: stacked)
                        system(stacked: stacked)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(.ink)
            .scrollPosition($position)
            .onChange(of: model.report?.started) { position.scrollTo(edge: .top) }
            .debugAnchor("scroll")
        }
        .debugAnchor("protection-page")
    }

    private var scanStatus: String? {
        if model.stopping { return nil }
        if let report = model.report { return report.status }
        return model.canScan && !model.isBusy ? String(localized: "No scan report") : nil
    }

    private var engine: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(scanStatus ?? model.status)
                    .font(.system(size: 36, weight: .bold))
                    .tracking(-0.8)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if model.isBusy {
                    GlassButton(model.stopping ? String(localized: "Stopping…") : String(localized: "Stop"),
                                icon: "stop.fill", action: model.cancel)
                        .fixedSize()
                        .disabled(model.stopping)
                        .keyboardShortcut(".", modifiers: .command)
                        .debugAnchor("protection-stop")
                } else if !model.isIsolated {
                    if model.hasUpdater {
                        GlassButton(String(localized: "Update Signatures"), icon: "arrow.down.circle",
                                    kind: model.canScan ? .normal : .prominent, action: model.update)
                            .fixedSize()
                            .debugAnchor("protection-update")
                    }
                    IconButton("arrow.clockwise", label: String(localized: "Refresh"), action: model.refresh)
                        .debugAnchor("protection-refresh")
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                if scanStatus != nil {
                    HStack(spacing: 6) {
                        if model.activity == .inspecting || model.activity == .updating {
                            ProgressView().controlSize(.small)
                        }
                        Text(model.status).font(.rowLabel.weight(.semibold))
                    }
                }
                Text(model.detail)
                if model.hasUpdater {
                    Text("Scans require signatures from the last 7 days. Updating uses the network and your freshclam configuration.")
                } else if case .available = model.engine {
                    Text("Scans require signatures from the last 7 days. No freshclam found next to clamscan.")
                }
            }
            .font(.rowLabel)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            if !model.isIsolated, !model.isBusy, !model.canScan || model.updateFailed {
                HStack(spacing: 16) {
                    if case .missing = model.engine {
                        Link(String(localized: "ClamAV downloads"), destination: URL(string: "https://www.clamav.net/downloads")!)
                    }
                    Link(String(localized: "Set up signature updates"),
                         destination: URL(string: "https://docs.clamav.net/manual/Usage/SignatureManagement.html")!)
                }
                .font(.callout.weight(.medium))
                .underline()
            }
            if let message = model.updateMessage {
                Text(message).font(.rowLabel).foregroundStyle(model.updateFailed ? Color.orange : Color.primary)
            }
        }
        .padding(.horizontal, Metrics.gridTilePadding)
        .padding(.vertical, 12)
        .debugAnchor("protection-engine")
    }

    private func scans(stacked: Bool) -> some View {
        WorkspaceCard {
            VStack(alignment: .leading, spacing: stacked ? 9 : 14) {
                Text("Scan files")
                    .font(.system(size: 18, weight: .bold))
                    .frame(minHeight: Metrics.controlHeight)
                    .accessibilityAddTraits(.isHeader)
                Text("Scans run locally on demand. Toolsy leaves every file in place.")
                    .font(.rowLabel).foregroundStyle(.secondary)
                    .frame(minHeight: stacked ? 0 : 32, alignment: .topLeading)
                option("bolt", title: String(localized: "Quick scan"),
                       detail: String(localized: "Downloads, Desktop and your LaunchAgents folder."),
                       action: String(localized: "Scan"), key: "quick") { model.scan(.quick) }
                Hairline()
                option("folder", title: String(localized: "Files and folders"),
                       detail: String(localized: "Choose items in Finder or drop them on this page."),
                       action: String(localized: "Choose…"), key: "choose", perform: choose)
                Hairline()
                option("house", title: String(localized: "Home folder"),
                       detail: String(localized: "Accessible files in your home folder, including hidden files. This can take a while."),
                       action: String(localized: "Scan"), key: "home") { model.scan(.home) }
                Text("Files over 100 MiB, cloud-only files and symbolic links are reported as skipped.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func option(_ symbol: String, title: String, detail: String, action: String, key: String,
                        perform: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            SymbolImage(symbol).font(.system(size: 18, weight: .medium))
                .foregroundStyle(.secondary).frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            GlassButton(action, kind: key == "quick" && model.canScan ? .prominent : .normal, action: perform)
                .fixedSize()
                .disabled(!model.canScan || model.isBusy)
                .accessibilityLabel(title)
                .debugAnchor("protection-\(key)")
        }
        .frame(minHeight: 52)
    }

    private func choose() {
        guard !model.isSimulated, model.canScan, !model.isBusy else { return }
        let picker = NSOpenPanel()
        picker.title = String(localized: "Choose files and folders to scan")
        picker.prompt = String(localized: "Scan")
        picker.canChooseFiles = true
        picker.canChooseDirectories = true
        picker.allowsMultipleSelection = true
        picker.resolvesAliases = false
        Task {
            let urls = await panel.chooseFiles(picker)
            if !urls.isEmpty { model.scan(.selection, selection: urls) }
        }
    }

    private func system(stacked: Bool) -> some View {
        WorkspaceCard {
            VStack(alignment: .leading, spacing: stacked ? 9 : 14) {
                HStack {
                    Text("macOS protections")
                        .font(.system(size: 18, weight: .bold)).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 4)
                    GlassButton(String(localized: "Check Now"), isBusy: model.activity == .checkingMac, action: model.checkMac)
                        .disabled(model.isBusy || model.isSimulated)
                        .debugAnchor("protection-mac")
                }
                Text("Reads system settings without changing them or scanning files.")
                    .font(.rowLabel).foregroundStyle(.secondary)
                    .frame(minHeight: stacked ? 0 : 32, alignment: .topLeading)
                systemRow(.gatekeeper, name: String(localized: "Gatekeeper"), detail: String(localized: "Checks downloaded apps before launch."))
                Hairline()
                systemRow(.integrity, name: String(localized: "System Integrity Protection"), detail: String(localized: "Restricts changes to system files."))
                Hairline()
                systemRow(.fileVault, name: String(localized: "FileVault"), detail: String(localized: "Protects data on the startup disk."))
                if let time = model.checkedAt {
                    Text("Checked \(time.formatted(date: .abbreviated, time: .shortened))")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
        }
        .debugAnchor("protection-system")
    }

    private func systemRow(_ check: MacProtection, name: String, detail: String) -> some View {
        let state = model.protections[check]
        let status = switch state {
        case .on: String(localized: "On")
        case .off: String(localized: "Off")
        case .unknown: String(localized: "Unknown")
        case nil: String(localized: "Not checked")
        }
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.system(size: 14, weight: .medium))
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            let tint = state == .on ? Color.green : state == .off ? Color.orange : .secondary
            HStack(spacing: 5) {
                if let state {
                    Image(systemName: state == .on ? "checkmark.circle.fill" :
                            state == .off ? "exclamationmark.triangle.fill" : "questionmark.circle")
                        .foregroundStyle(tint)
                        .accessibilityHidden(true)
                }
                Text(status).font(.rowValue).foregroundStyle(state == nil ? .secondary : .primary)
            }
            .fixedSize()
        }
        .frame(minHeight: 52)
        .accessibilityElement(children: .combine)
    }
}

private struct ScanResults: View {
    let report: ProtectionReport
    @Environment(ProtectionModel.self) private var model
    @State private var showSkipped = false
    @State private var showErrors = false
    @State private var showSelection = false

    var body: some View {
        WorkspaceCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    if report.ended == nil { ProgressView().controlSize(.small) }
                    Text(report.description)
                        .font(.system(size: 15, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if let ended = report.ended {
                        elapsed(until: ended)
                        GlassButton(String(localized: "Scan Again"), icon: "arrow.clockwise", action: model.scanAgain)
                            .disabled(model.isBusy || !model.canScan)
                            .debugAnchor("protection-repeat")
                        IconButton("xmark", label: String(localized: "Clear Report"), action: model.clearReport)
                            .disabled(model.isBusy)
                            .debugAnchor("protection-clear")
                    } else {
                        TimelineView(.periodic(from: report.started, by: 1)) { tick in elapsed(until: tick.date) }
                    }
                }
                EqualColumns(spacing: 12) {
                    count(String(localized: "Files scanned"), report.scanned)
                    count(String(localized: "Detections"), report.findings.count, tint: .red)
                    count(String(localized: "Skipped"), report.skipped.count, tint: .orange)
                    count(String(localized: "Errors"), report.errors.count, tint: .orange)
                }
                if report.findings.count > 0 {
                    Text("Detections can be false positives. Don’t open flagged files until you’ve reviewed them.")
                        .font(.rowLabel).foregroundStyle(.secondary)
                    entries(report.findings)
                }
                if !report.selection.isEmpty {
                    DisclosureGroup(String(localized: "Selected items: \(report.selection.count)"), isExpanded: $showSelection) {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(report.selection.indices, id: \.self) { index in
                                path(report.selection[index])
                            }
                        }
                    }
                    .debugAnchor("protection-selection")
                }
                if report.errors.count > 0 {
                    DisclosureGroup(String(localized: "Error details"), isExpanded: $showErrors) { entries(report.errors) }
                        .debugAnchor("protection-errors")
                }
                if report.skipped.count > 0 {
                    DisclosureGroup(String(localized: "Why items were skipped"), isExpanded: $showSkipped) {
                        if let reasons = report.skipped.reasons {
                            let sorted = reasons.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
                            VStack(spacing: 6) {
                                ForEach(sorted, id: \.key) { reason, count in
                                    HStack {
                                        Text(reason).font(.rowLabel)
                                        Spacer()
                                        Text(count.formatted()).font(.rowValue)
                                    }
                                    .accessibilityElement(children: .combine)
                                }
                            }
                            .padding(.vertical, 8)
                        }
                        entries(report.skipped)
                    }
                    .debugAnchor("protection-skipped")
                }
            }
        }
        .debugAnchor("protection-report")
    }

    private func elapsed(until end: Date) -> some View {
        let duration = Duration.seconds(max(0, end.timeIntervalSince(report.started)))
        return Label(duration.formatted(.time(pattern: .hourMinuteSecond)), systemImage: "clock")
            .foregroundStyle(.secondary)
            .font(.rowValue)
            .fixedSize()
            .tickingValue()
    }

    private func count(_ title: String, _ value: Int, tint: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value.formatted()).font(.system(size: 30, weight: .bold).monospacedDigit())
                .tracking(-0.6).lineLimit(1).minimumScaleFactor(0.65)
                .foregroundStyle(value > 0 ? tint : .primary).tickingValue()
            Text(title).font(.rowLabel).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func path(_ url: URL) -> some View {
        Text(verbatim: String(url.path.debugDescription.dropFirst().dropLast()))
            .font(.callout).foregroundStyle(.secondary)
            .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
    }

    private func entries(_ group: ProtectionReport.Entries) -> some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(group.items) { entry in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: entry.reason).font(.rowLabel).textSelection(.enabled)
                        if let url = entry.url { path(url) }
                    }
                    Spacer(minLength: 0)
                    if let url = entry.url {
                        IconButton("folder", label: String(localized: "Show in Finder")) {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                    }
                }
            }
            if group.count > group.items.count {
                Text("Showing the first \(group.items.count) items.").foregroundStyle(.secondary)
            }
        }
    }
}
