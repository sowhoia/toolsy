import QuickLook
import SwiftUI

extension LargeFile.Kind {
    var label: String {
        switch self {
        case .video: String(localized: "Video")
        case .archives: String(localized: "Archives and disk images")
        case .installers: String(localized: "Apps and installers")
        case .documents: String(localized: "Documents")
        case .other: String(localized: "Other")
        }
    }

    var symbol: String {
        switch self {
        case .video: "film"
        case .archives: "archivebox"
        case .installers: "shippingbox"
        case .documents: "doc.text"
        case .other: "doc"
        }
    }
}

struct LargeFilesPage: View {
    @Environment(LargeFilesModel.self) private var model
    @Environment(PanelState.self) private var panel
    @Environment(ShelfModel.self) private var shelf

    var body: some View {
        @Bindable var model = model
        CleanUpBrowser(part: .files, scanning: model.scanning, scan: model.scan, trash: model.trash, undo: model.undo,
                       issue: $model.issue) {
            HStack(alignment: .top, spacing: 16) {
                if panel.isExpanded { sidebar.frame(width: 246) }
                VStack(spacing: 10) {
                    controls
                    list
                    actions
                }
            }
        }
        .quickLookPreview($model.preview)
        .background { ToolPageKeys(panel: panel, page: .largeFiles, escape: escape, press: press) }
        .onAppear { model.start() }
        .onChange(of: panel.isVisible) { model.start() }
        .onDisappear { if panel.currentPage != .largeFiles { model.stop() } }
    }

    private var controls: some View {
        @Bindable var model = model
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                ProgramSearchField(query: $model.query, prompt: String(localized: "Search files")).debugAnchor("files-search")
                MenuPicker(selection: $model.order,
                           options: [.init(value: .size, label: String(localized: "Size")),
                                     .init(value: .age, label: String(localized: "Oldest first"))],
                           label: String(localized: "Sort by"), icon: "arrow.up.arrow.down")
                    .debugAnchor("files-order")
            }
            if !panel.isExpanded {
                HStack(spacing: 8) {
                    MenuPicker(selection: $model.kind, options: [.init(value: nil, label: String(localized: "All kinds"))] +
                               LargeFile.Kind.allCases.map { .init(value: $0, label: $0.label, icon: $0.symbol) },
                               label: String(localized: "File kind"), fillsWidth: true)
                        .debugAnchor("files-kind")
                    threshold
                }
            }
        }
    }

    private var threshold: some View {
        @Bindable var model = model
        return MenuPicker(selection: $model.limit, options: LargeFile.Limit.allCases.map {
            .init(value: $0, label: "> " + Format.storage($0.rawValue))
        }, label: String(localized: "Larger than"), fillsWidth: panel.isExpanded)
        .debugAnchor("files-threshold")
    }

    private var sidebar: some View {
        let files = model.matches
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                threshold
                VStack(spacing: 6) {
                    category(nil, files)
                    Hairline().padding(.horizontal, 8)
                    ForEach(LargeFile.Kind.allCases, id: \.self) { kind in
                        category(kind, files.filter { $0.kind == kind })
                    }
                }
                .padding(5)
                .groupSurface()
                Text("Only local files indexed by Spotlight are shown. Press Space to preview.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Metrics.gridTilePadding)
            }
        }
    }

    private func category(_ kind: LargeFile.Kind?, _ files: [LargeFile]) -> some View {
        let selected = model.kind == kind
        return Button { model.kind = kind } label: {
            HStack(spacing: 10) {
                SymbolImage(kind?.symbol ?? "square.grid.2x2")
                    .frame(width: 20).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(kind?.label ?? String(localized: "All kinds")).font(.system(size: 13, weight: .semibold))
                    Text(Format.briefStorage(files.reduce(0) { $0 + $1.size }))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text(verbatim: files.count.formatted()).font(.rowValue)
            }
            .padding(8)
            .background { if selected { Color.clear.cellSurface(isSelected: true) } }
            .contentShape(.rect)
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .debugAnchor("files-group:" + (kind.map { String(describing: $0) } ?? "all"))
    }

    @ViewBuilder private var list: some View {
        let groups = model.groups
        if model.scanning {
            ProgressView(String(localized: "Scanning…"))
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if groups.isEmpty {
            if model.kind != nil || !model.query.isEmpty {
                EmptyState(String(localized: "Nothing found"), symbol: "magnifyingglass",
                           actionTitle: String(localized: "Clear filters")) {
                    model.kind = nil
                    model.query = ""
                }
                .frame(maxHeight: .infinity)
            } else {
                EmptyState(String(localized: "No large files found"), symbol: "doc.text.magnifyingglass",
                           message: String(localized: "Try a smaller size or check which folders Spotlight indexes."),
                           actionTitle: String(localized: "Scan Again"), action: model.scan)
                    .frame(maxHeight: .infinity)
            }
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 5) {
                        ForEach(groups, id: \.kind) { group in
                            HStack {
                                Text(group.kind.label).accessibilityAddTraits(.isHeader)
                                Spacer()
                                Text(Format.briefStorage(group.files.reduce(0) { $0 + $1.size })).monospacedDigit()
                            }
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.top, 9)
                            ForEach(group.files) { file in
                                LargeFileRow(file: file)
                            }
                        }
                    }
                    .padding(5)
                }
                .groupSurface()
                .debugAnchor("scroll")
                .onChange(of: model.cursor) { _, id in if let id { proxy.scrollTo(id) } }
            }
        }
    }

    private var actions: some View {
        let chosen = model.chosen
        let all = model.visible.count
        let total = Format.briefStorage(chosen.reduce(0) { $0 + $1.size })
        return HStack(spacing: 10) {
            CheckBox(String(localized: "Select All"), state: chosen.isEmpty ? .off : chosen.count == all ? .on : .mixed,
                     set: model.chooseAll)
                .disabled(all == 0)
                .help(String(localized: "Select All"))
                .debugAnchor("files-select-all")
            Text("Selected items: \(chosen.count)")
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .lineLimit(1)
            Spacer(minLength: 0)
            IconButton("tray.and.arrow.down", label: String(localized: "Put on shelf")) {
                shelf.add(chosen.map(\.item.url))
                panel.push(.shelf)
            }
            .disabled(chosen.isEmpty)
            .debugAnchor("files-shelf")
            GlassButton(chosen.isEmpty ? String(localized: "Move to Trash") : String(localized: "Move \(total) to Trash"),
                        icon: "trash", kind: .prominent, action: model.ask)
                .disabled(chosen.isEmpty)
                .debugAnchor("files-trash")
        }
        .padding(.leading, Metrics.gridTilePadding)
        .padding(.bottom, 2)
    }

    private func escape() -> Bool {
        if model.preview != nil { model.preview = nil }
        else if !model.query.isEmpty { model.query = "" }
        else if !model.selection.isEmpty { model.chooseAll(false) }
        else if model.kind != nil { model.kind = nil }
        else { panel.push(.cleanUp) }
        return true
    }

    private func press(_ key: ToolPageKeys.Key) -> Bool {
        guard !model.trash.busy else { return false }
        if key.modifiers.isEmpty {
            if key.code == 125 || key.code == 126 {
                model.cursor = key.step(model.visible.map(\.id), from: model.cursor)
                if model.preview != nil { model.preview = model.visible.first { $0.id == model.cursor }?.item.url }
                return true
            }
            if key.code == 36 || key.code == 76 || key.code == 49 && (!key.inField || model.query.isEmpty) {
                guard let file = model.visible.first(where: { $0.id == model.cursor }) ?? model.visible.first else { return false }
                if key.code == 49 { model.look(file) } else { model.toggle(file) }
                return true
            }
        }
        return key.search(&model.query)
    }
}

private struct LargeFileRow: View {
    let file: LargeFile
    @Environment(LargeFilesModel.self) private var model
    @Environment(PanelState.self) private var panel
    @Environment(ShelfModel.self) private var shelf

    var body: some View {
        let selected = model.selection.contains(file.id)
        let size = Format.briefStorage(file.size)
        let date = file.date.formatted(date: .abbreviated, time: .omitted)
        let folder = (file.path as NSString).deletingLastPathComponent
        HStack(spacing: 8) {
            Button { model.toggle(file) } label: {
                HStack(spacing: 9) {
                    CheckMark(state: selected ? .on : .off)
                    if model.disk?.simulated == false {
                        ShelfThumbnail(item: ShelfItem(url: file.item.url, modified: file.date), size: 28)
                    } else {
                        SymbolImage(file.kind.symbol).font(.system(size: 18)).foregroundStyle(.secondary)
                            .frame(width: 28, height: 28)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.name).font(.system(size: 13, weight: .medium))
                        Text(panel.isExpanded ? folder : date + "  ·  " + folder)
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    if panel.isExpanded {
                        Text(date).font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                    }
                    Text(size).font(.rowValue).fixedSize()
                        .frame(minWidth: 60, alignment: .trailing)
                }
                .frame(height: 40)
                .contentShape(.rect)
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityLabel(file.path + ", " + date + ", " + size)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .debugAnchor("file:" + file.name)
            IconMenu("ellipsis", label: String(localized: "File actions")) {
                Button(String(localized: "Quick Look"), systemImage: "eye") { model.look(file) }
                Button(String(localized: "Show in Finder"), systemImage: "folder") { model.reveal(file) }
                Button(String(localized: "Put on shelf"), systemImage: "tray.and.arrow.down") {
                    shelf.add([file.item.url])
                    panel.push(.shelf)
                }
            }
        }
        .help(file.path)
        .padding(.horizontal, 8)
        .background { if model.cursor == file.id { Color.clear.cellSurface(isSelected: true) } }
    }
}

extension LargeFilesModel {
    func look(_ file: LargeFile) {
        cursor = file.id
        guard disk?.simulated == false else { return }
        preview = preview == nil ? file.item.url : nil
    }

    func reveal(_ file: LargeFile) {
        if disk?.simulated == false { ToolExchange.live.reveal([file.item.url]) }
    }
}
