import SwiftUI

struct AppsPage: View {
    @Environment(AppsModel.self) private var model
    @Environment(PanelState.self) private var panel

    var body: some View {
        @Bindable var model = model
        CleanUpBrowser(part: .apps, scanning: model.scanning, scan: model.scan, trash: model.trash, undo: model.undo,
                       issue: $model.issue) {
            if panel.isExpanded {
                HStack(alignment: .top, spacing: 16) {
                    list.frame(maxWidth: .infinity)
                    if let app = model.current {
                        AppReview(app: app).frame(maxWidth: .infinity)
                    }
                }
            } else if let app = model.current {
                AppReview(app: app)
            } else {
                list
            }
        }
        .background { ToolPageKeys(panel: panel, page: .apps, escape: escape, press: press) }
        .onAppear { model.start() }
        .onChange(of: panel.isVisible) { model.start() }
        .onDisappear { if panel.currentPage != .apps { model.stop() } }
        .onChange(of: model.query) { filterChanged() }
        .onChange(of: model.onlyUnused) { filterChanged() }
    }

    private var list: some View {
        @Bindable var model = model
        let visible = model.visible
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ProgramSearchField(query: $model.query, prompt: String(localized: "Search apps"))
                    .debugAnchor("apps-search")
                MenuPicker(selection: $model.order,
                           options: [.init(value: .size, label: String(localized: "Size")),
                                     .init(value: .name, label: String(localized: "Name")),
                                     .init(value: .lastUse, label: String(localized: "Last used"))],
                           label: String(localized: "Sort by"), icon: "arrow.up.arrow.down")
                    .debugAnchor("apps-order")
            }
            HStack {
                CheckRow(String(localized: "Unused for six months"), isOn: model.onlyUnused, set: { model.onlyUnused = $0 }) {
                    Text("Unused for six months")
                        .font(.system(size: 12, weight: .medium))
                }
                .debugAnchor("apps-unused")
                Spacer()
                Text("Apps: \(visible.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, Metrics.gridTilePadding)
            .padding(.vertical, 3)
            if visible.isEmpty {
                empty.frame(maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(visible) { app in
                                Button { model.select(app) } label: {
                                    AppLine(app: app)
                                        .padding(.horizontal, 8)
                                        .frame(height: 46)
                                        .contentShape(.rect)
                                        .background {
                                            if model.cursor == app.id { Color.clear.cellSurface(isSelected: true) }
                                        }
                                }
                                .buttonStyle(RowButtonStyle())
                                .accessibilityAddTraits(model.cursor == app.id ? .isSelected : [])
                                .debugAnchor("app:" + app.name)
                            }
                        }
                        .padding(5)
                    }
                    .groupSurface()
                    .debugAnchor("scroll")
                    .onChange(of: model.cursor, initial: true) { _, id in if let id { proxy.scrollTo(id) } }
                }
            }
        }
    }

    private var empty: some View {
        Group {
            if model.scanning {
                ProgressView(String(localized: "Scanning…")).controlSize(.small)
            } else if model.apps.isEmpty {
                EmptyState(String(localized: "No installed apps found"), symbol: "square.grid.2x2",
                           message: String(localized: "Check Applications or drop an installed app here."),
                           actionTitle: String(localized: "Scan Again"), action: model.scan)
            } else {
                EmptyState(String(localized: "Nothing found"), symbol: "magnifyingglass",
                           actionTitle: String(localized: "Clear filters")) {
                    model.query = ""
                    model.onlyUnused = false
                }
            }
        }
    }

    private func filterChanged() {
        if let app = model.current, model.visible.contains(where: { $0.id == app.id }) { return }
        let first = model.visible.first
        model.cursor = first?.id
        if panel.isExpanded, let first { model.select(first) } else { model.back() }
    }

    private func escape() -> Bool {
        if !panel.isExpanded, model.current != nil { model.back() }
        else if !model.query.isEmpty { model.query = "" }
        else if model.onlyUnused { model.onlyUnused = false }
        else { panel.push(.cleanUp) }
        return true
    }

    private func press(_ key: ToolPageKeys.Key) -> Bool {
        guard !model.trash.busy else { return false }
        if key.modifiers.isEmpty {
            if key.code == 36 || key.code == 76 {
                if model.current != nil { model.ask() }
                else if let app = model.visible.first(where: { $0.id == model.cursor }) ?? model.visible.first { model.select(app) }
                return true
            }
            if key.code == 125 || key.code == 126 {
                guard panel.isExpanded || model.current == nil else { return false }
                model.cursor = key.step(model.visible.map(\.id), from: model.cursor)
                if panel.isExpanded, let app = model.apps.first(where: { $0.id == model.cursor }) { model.select(app) }
                return true
            }
        }
        guard panel.isExpanded || model.current == nil else { return false }
        return key.search(&model.query)
    }
}

private struct AppLine: View {
    let app: InstalledApp
    var detail = false
    @Environment(AppsModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            icon.frame(width: detail ? 48 : 32, height: detail ? 48 : 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name)
                    .font(.system(size: detail ? 18 : 13, weight: .semibold))
                    .lineLimit(detail ? nil : 1)
                let usage = app.lastUse.map { date in
                    let day = date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
                    return String(localized: "Last opened \(day)")
                } ?? String(localized: "Last use unknown")
                Text([app.version, usage].compactMap { $0 }.joined(separator: "  ·  "))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(detail ? nil : 1)
                    .minimumScaleFactor(0.9)
            }
            Spacer(minLength: 0)
            if app.protected {
                Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary)
                    .accessibilityLabel(String(localized: "Protected app"))
            }
            Text(app.size.map(Format.briefStorage) ?? (model.scanning ? "…" : String(localized: "Unknown")))
                .font(.system(size: detail ? 19 : 13, weight: detail ? .bold : .medium).monospacedDigit())
                .fixedSize()
        }
        .multilineTextAlignment(.leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var icon: some View {
        if model.disk?.simulated == false {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.id)).resizable().interpolation(.high)
        } else {
            let symbols = ["Arc": "globe.americas.fill", "Sketch": "diamond.fill", "Pixelmator Pro": "photo.artframe",
                           "Things": "checkmark.square.fill", "Bear": "note.text", "Linear": "circle.lefthalf.filled",
                           "Transmit": "shippingbox.fill", "IINA": "play.circle.fill"]
            SymbolImage(symbols[app.name] ?? "app.fill")
                .font(.system(size: detail ? 34 : 23, weight: .medium))
                .accessibilityHidden(true)
        }
    }
}

private struct AppReview: View {
    let app: InstalledApp
    @Environment(AppsModel.self) private var model
    @Environment(PanelState.self) private var panel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !panel.isExpanded {
                GlassButton(String(localized: "All apps"), icon: "chevron.left", action: model.back)
                    .debugAnchor("apps-back")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    AppLine(app: app, detail: true)
                    Text(model.disk?.display(app.id) ?? app.id)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Hairline()
                    if app.protected {
                        EmptyState(String(localized: "Protected app"), symbol: "lock",
                                   message: String(localized: "Toolsy leaves Apple apps, itself and apps it can’t identify in place."))
                    } else if let review = model.review {
                        contents(review)
                    } else {
                        ProgressView(String(localized: "Looking for related files…")).controlSize(.small)
                    }
                }
                .padding(Metrics.gridTilePadding)
            }
            .frame(maxWidth: .infinity)
            .groupSurface()
            .debugAnchor("app-review")
            if !app.protected {
                let title = model.total.map { String(localized: "Move \(Format.briefStorage($0)) to Trash") }
                    ?? String(localized: "Move to Trash")
                GlassButton(title, icon: "trash", kind: .prominent, fillsWidth: true, action: model.ask)
                    .disabled(model.review == nil)
                    .debugAnchor("app-remove")
            }
        }
    }

    @ViewBuilder private func contents(_ review: AppRemoval.Review) -> some View {
        if review.inaccessible {
            Label(String(localized: "Some data is inaccessible. macOS can block containers without Full Disk Access."),
                  systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange).font(.caption)
        }
        if review.unverified {
            Text("Toolsy couldn’t verify the app’s signature, so its data will stay in place.")
                .font(.rowLabel).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if review.shared {
            Text("Shared data was left out.").font(.rowLabel).foregroundStyle(.secondary)
        } else if review.items.isEmpty {
            Text("No related files found.").font(.rowLabel).foregroundStyle(.secondary)
        } else {
            ForEach([false, true], id: \.self) { byName in
                let items = review.items.filter { $0.byName == byName }
                if !items.isEmpty {
                    Text(byName ? String(localized: "Name matches only") : String(localized: "Related files"))
                        .font(.tileTitle)
                        .accessibilityAddTraits(.isHeader)
                    if byName {
                        Label {
                            Text("Check these folders first. Another app may use them.").foregroundStyle(.secondary)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                        }
                        .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(items) { item in
                        let size = Format.briefStorage(item.size)
                        CheckRow(item.title + ", " + item.item.name + ", " + size, isOn: model.included.contains(item.id),
                                 set: { model.choose(item.id, $0) }) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.title).font(.rowLabel)
                                Text(item.item.name).font(.caption).foregroundStyle(.secondary)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            Text(size).font(.rowValue).fixedSize()
                        }
                        .help(model.disk?.display(item.id) ?? item.id)
                        .contextMenu {
                            Button(String(localized: "Show in Finder"), systemImage: "folder") {
                                if model.disk?.simulated == false { ToolExchange.live.reveal([item.item.url]) }
                            }
                        }
                        .debugAnchor("app-data:" + item.folder)
                    }
                }
            }
        }
    }
}

private extension AppRemoval.Leftover {
    var title: String {
        switch folder {
        case "Application Support": String(localized: "App data")
        case "Caches": String(localized: "Caches")
        case "Preferences": String(localized: "Preferences")
        case "Containers": String(localized: "Containers")
        case "Saved Application State": String(localized: "Saved state")
        case "HTTPStorages": String(localized: "HTTP storage")
        case "Logs": String(localized: "Logs")
        case "LaunchAgents": String(localized: "Launch agents")
        case "Cookies": String(localized: "Cookies")
        default: folder
        }
    }
}
