import QuickLook
import SwiftUI

struct ShelfPage: View {
    @Environment(ShelfModel.self) private var shelf
    @Environment(PanelState.self) private var panel
    @FocusState private var searching: Bool
    @State private var preview: URL?

    private var summary: String {
        let files = shelf.items
        return String(localized: "Files: \(files.count)") + "   " + ShelfModel.size(files)
    }

    var body: some View {
        VStack(spacing: Metrics.tileSpacing) {
            if !panel.isExpanded {
                PageHeader(title: PanelTab.shelf.label, subtitle: shelf.items.isEmpty ? nil : summary,
                           showsBack: true, onBack: panel.pop) {
                    EmptyView()
                } accessory: {
                    if !shelf.items.isEmpty { addButton }
                    options
                }
            }
            if let issue = shelf.readError {
                InlineBanner(issue, action: .init(title: String(localized: "Retry"), perform: shelf.load))
            } else {
                if let issue = shelf.error { InlineBanner(issue, onDismiss: { shelf.error = nil }) }
                if !shelf.removed.isEmpty {
                    HStack {
                        Text("Removed from shelf").font(.rowLabel)
                        Spacer()
                        GlassButton(String(localized: "Undo"), icon: "arrow.uturn.backward", action: shelf.undo)
                            .debugAnchor("shelf-undo")
                    }
                    .padding(.horizontal, Metrics.gridTilePadding)
                }
                if shelf.items.isEmpty {
                    welcome
                } else if panel.isExpanded {
                    GeometryReader { area in
                        HStack(alignment: .top, spacing: 16) {
                            list.frame(width: min(490, max(336, area.size.width * 0.44)))
                            if let item = shelf.current {
                                detail(item)
                            } else { emptyResults.frame(maxHeight: .infinity) }
                        }
                    }
                } else {
                    list
                }
            }
        }
        .frame(maxHeight: panel.isExpanded ? .infinity : panel.maxPageHeight, alignment: .top)
        .quickLookPreview($preview, in: shelf.shown.filter { !$0.missing }.map(\.url))
        .background { ToolPageKeys(panel: panel, page: .shelf, escape: escape, press: press) }
        .onChange(of: panel.isVisible, initial: true) {
            shelf.refresh()
            if !panel.isVisible { preview = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if panel.isVisible { shelf.refresh() }
        }
    }

    private var addButton: some View {
        GlassButton(String(localized: "Add files"), icon: "plus", kind: .prominent, isBusy: shelf.working > 0,
                    action: shelf.chooseFiles).debugAnchor("shelf-add")
    }

    private var options: some View {
        IconMenu("ellipsis", label: String(localized: "Shelf options")) {
            Toggle(String(localized: "Remove after dragging out"),
                   isOn: Binding(get: { shelf.removeAfterDrag }, set: { shelf.setRemoveAfterDrag($0) }))
            Divider()
            Button(String(localized: "Select All"), systemImage: "checkmark.circle", action: shelf.selectAll)
                .disabled(shelf.shown.isEmpty)
            Button(String(localized: "Clear shelf"), systemImage: "tray") { shelf.remove(Set(shelf.items.map(\.id))) }
                .disabled(shelf.items.isEmpty)
        }
        .debugAnchor("shelf-options")
    }

    private var welcome: some View {
        VStack(spacing: 12) {
            Image(systemName: "tray.and.arrow.down").font(.system(size: 39)).accessibilityHidden(true)
            Text("Drop files here").font(.system(size: 21, weight: .bold))
            Text("Keep files, links and text here to drag into other apps.")
                .font(.rowLabel).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            addButton.padding(.top, 5)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: panel.isExpanded ? .infinity : nil)
        .overlay(alignment: .topTrailing) { if panel.isExpanded { options } }
    }

    private var emptyResults: some View {
        EmptyState(String(localized: "Nothing found"), symbol: "magnifyingglass", actionTitle: String(localized: "Clear the search")) {
            shelf.query = ""
        }
    }

    private var list: some View {
        @Bindable var shelf = shelf
        let shown = shelf.shown
        let room = panel.maxPageHeight - 148 - (shelf.removed.isEmpty ? 0 : 36)
        return VStack(spacing: 8) {
            if panel.isExpanded {
                HStack(spacing: 8) {
                    Text(summary).font(.rowLabel).monospacedDigit().padding(.leading, Metrics.gridTilePadding)
                    Spacer(minLength: 0)
                    addButton
                    options
                }
            }
            ProgramSearchField(query: $shelf.query)
                .focused($searching)
                .debugAnchor("shelf-search")
            if shown.isEmpty {
                if !panel.isExpanded { emptyResults }
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                                row(item).id(item.id).debugAnchor("shelf-row:\(index)")
                            }
                        }
                        .padding(6)
                    }
                    .scrollIndicators(.hidden)
                    .frame(height: panel.isExpanded ? nil : min(max(68, room), CGFloat(shown.count) * 56 + 10))
                    .groupSurface()
                    .clipShape(.rect(cornerRadius: Metrics.tileRadius))
                    .onChange(of: shelf.cursor) { if let id = shelf.cursor { reader.scrollTo(id) } }
                    .onChange(of: shown.first?.id) { if let id = shown.first?.id { reader.scrollTo(id, anchor: .top) } }
                }
                footer
            }
        }
    }

    private func row(_ item: ShelfItem) -> some View {
        let chosen = shelf.selected.contains(item.id)
        let focused = shelf.selected.isEmpty && shelf.current?.id == item.id
        let surface = TileSurface.choice(chosen)
        return Button {
            let flags = NSApp.currentEvent?.modifierFlags ?? []
            searching = false
            shelf.select(item.id, command: flags.contains(.command), shift: flags.contains(.shift))
            if let event = NSApp.currentEvent, event.type == .leftMouseUp, event.clickCount == 2 { open([item]) }
        } label: {
            HStack(spacing: 10) {
                ShelfThumbnail(item: item, size: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name).font(.system(size: 13, weight: .semibold))
                    if item.missing {
                        Text("File unavailable").font(.caption).foregroundStyle(.orange)
                    } else {
                        Text(location(item)).font(.caption).tileSecondary()
                    }
                }
                .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if let bytes = item.bytes {
                    Text(Format.briefStorage(bytes)).font(.system(size: 12)).monospacedDigit().tileSecondary().fixedSize()
                }
                if chosen { Image(systemName: "checkmark").font(.tileTitle) }
            }
            .padding(.horizontal, 8)
            .frame(height: 54)
            .contentShape(.rect)
            .onTile(surface)
            .background {
                if chosen { RoundedRectangle(cornerRadius: 15).fill(Color.ink) }
                else if focused { Color.clear.cellSurface(radius: 15, isSelected: true) }
            }
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .help(item.url.path(percentEncoded: false))
        .shelfDrag(shelf) { chosen ? shelf.targets : [item] }
        .contextMenu { actions(chosen ? shelf.targets : [item]) }
    }

    private var footer: some View {
        let files = shelf.acted, dragged = shelf.targets
        let label = shelf.selected.isEmpty ? String(localized: "Drag all (\(dragged.count))") : String(localized: "Selected items: \(dragged.count)")
        return HStack(spacing: 8) {
            Label(label, systemImage: "square.stack.3d.up").font(.tileTitle).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.85)
                .contentShape(.rect)
                .shelfDrag(shelf) { dragged }
                .help(String(localized: "Drag files to another app"))
                .debugAnchor("shelf-drag")
            Spacer(minLength: 0)
            IconButton("eye", label: String(localized: "Quick Look")) { look() }
                .disabled(shelf.current?.missing != false).debugAnchor("shelf-look")
            IconButton("doc.on.doc", label: String(localized: "Copy files")) { copy(files) }
                .disabled(files.contains(where: \.missing)).debugAnchor("shelf-copy")
            IconButton("square.and.arrow.up", label: String(localized: "Share files")) {
                use(files) { try shelf.exchange.share($0) }
            }
            .disabled(files.contains(where: \.missing)).debugAnchor("shelf-share")
            IconMenu("ellipsis", label: String(localized: "File actions")) { actions(files) }.debugAnchor("shelf-actions")
        }
        .padding(.leading, Metrics.gridTilePadding)
        .padding(.trailing, 5)
        .frame(height: 40)
    }

    private func detail(_ item: ShelfItem) -> some View {
        VStack(spacing: 16) {
            GeometryReader { box in
                let size = max(1, min(box.size.width, box.size.height))
                ShelfThumbnail(item: item, size: size)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(.rect)
                    .shelfDrag(shelf) { shelf.selected.contains(item.id) ? shelf.targets : [item] }
            }
            Text(item.name).font(.system(size: 20, weight: .bold)).lineLimit(2).truncationMode(.middle)
            if item.missing {
                Text("Reconnect the drive or add the file again.").font(.rowLabel).foregroundStyle(.orange)
            } else {
                HStack(spacing: 12) {
                    if let type = item.type?.localizedDescription { Text(type) }
                    if let bytes = item.bytes { Text(Format.storage(bytes)) }
                    if let date = item.modified { Text(date, format: .dateTime.day().month().year()) }
                }
                .font(.rowLabel).monospacedDigit().foregroundStyle(.secondary)
                HStack {
                    GlassButton(String(localized: "Open"), icon: "arrow.up.forward.app") { open([item]) }
                    GlassButton(String(localized: "Show in Finder"), icon: "folder") { reveal([item]) }
                }
            }
            Hairline()
            Text(shelf.isSimulated ? location(item) + "/" + item.name : item.url.path(percentEncoded: false))
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
        }
        .multilineTextAlignment(.center)
        .padding(22)
        .groupSurface()
        .debugAnchor("shelf-detail")
    }

    private func location(_ item: ShelfItem) -> String {
        if shelf.isSimulated {
            return item.picture ? String(localized: "Pictures") : String(localized: "Documents")
        }
        let folder = item.url.deletingLastPathComponent()
        return folder.path == shelf.files.folder.path ? ToolKind.shelf.name : folder.lastPathComponent
    }

    @ViewBuilder private func actions(_ files: [ShelfItem]) -> some View {
        let missing = files.contains(where: \.missing)
        Group {
            Button(String(localized: "Open"), systemImage: "arrow.up.forward.app") { open(files) }
            Button(String(localized: "Show in Finder"), systemImage: "folder") { reveal(files) }
            Button(String(localized: "Copy files"), systemImage: "doc.on.doc") { copy(files) }
            Button(String(localized: "Copy path"), systemImage: "link") {
                use(files) { urls in
                    try shelf.exchange.copy([urls.map { $0.path(percentEncoded: false) }.joined(separator: "\n") as NSString])
                }
            }
            Button(String(localized: "Share files"), systemImage: "square.and.arrow.up") { use(files) { try shelf.exchange.share($0) } }
            Button(String(localized: "AirDrop"), systemImage: "airdrop") { use(files, action: shelf.exchange.airDrop) }
            Divider()
            Button(String(localized: "Compress to ZIP"), systemImage: "doc.zipper") { shelf.perform(.compress, on: files) }
            if files.allSatisfy(\.picture) {
                Menu(String(localized: "Convert pictures"), systemImage: "photo") {
                    ForEach(ShelfMedia.Conversion.allCases, id: \.self) { format in
                        Button(format == .half ? String(localized: "Half size") : format.rawValue) {
                            shelf.perform(.convert(format), on: files)
                        }
                    }
                }
                Button(String(localized: "Extract text"), systemImage: "text.viewfinder") { shelf.perform(.recognise, on: files) }
            }
            if files.allSatisfy(\.canMerge) {
                Button(String(localized: "Combine into PDF"), systemImage: "doc.on.doc") { shelf.perform(.merge, on: files) }
            }
            Divider()
            Button(String(localized: "Copy to folder…"), systemImage: "folder.badge.plus") { shelf.chooseFolder(for: files, move: false) }
            Button(String(localized: "Move to folder…"), systemImage: "folder") { shelf.chooseFolder(for: files, move: true) }
        }
        .disabled(missing || shelf.working > 0)
        Divider()
        Button(String(localized: "Remove from shelf"), systemImage: "minus.circle") { shelf.remove(Set(files.map(\.id))) }
    }

    private func use(_ files: [ShelfItem], action: ([URL]) throws -> Void) {
        do { try action(shelf.locate(files)) } catch { shelf.error = error.localizedDescription }
    }

    private func reveal(_ files: [ShelfItem]) {
        use(files, action: shelf.exchange.reveal)
    }

    private func open(_ files: [ShelfItem]) {
        use(files) { for url in $0 { try shelf.exchange.open(url) } }
    }

    private func copy(_ files: [ShelfItem]) {
        use(files) { try shelf.exchange.copy($0 as [NSURL]) }
    }

    private func look() {
        guard !shelf.isSimulated, let item = shelf.current else { return }
        if preview == nil { use([item]) { preview = $0.first } } else { preview = nil }
    }

    private func escape() -> Bool {
        if preview != nil { preview = nil; return true }
        if !shelf.query.isEmpty { shelf.query = ""; return true }
        if !shelf.selected.isEmpty { shelf.deselect(); return true }
        if !panel.isExpanded { panel.pop(); return true }
        return false
    }

    private func press(_ key: ToolPageKeys.Key) -> Bool {
        let shown = shelf.shown
        let files = shelf.acted
        if key.modifiers == .command {
            switch key.code {
            case 0 where !key.inField || shelf.query.isEmpty: shelf.selectAll()
            case 8 where !key.inField || !shelf.selected.isEmpty: copy(files)
            case 51 where !key.inField || !shelf.selected.isEmpty: shelf.remove(Set(files.map(\.id)))
            case 6 where !shelf.removed.isEmpty: shelf.undo()
            default: return false
            }
            return true
        }
        guard key.modifiers.isSubset(of: [.shift, .option]) else { return false }
        switch key.code {
        case 125, 126:
            guard !shown.isEmpty else { return false }
            let current = shown.firstIndex { $0.id == shelf.cursor }
            let next = key.code == 125 ? (current ?? -1) + 1 : (current ?? shown.count) - 1
            shelf.select(shown[min(shown.count - 1, max(0, next))].id, shift: key.modifiers.contains(.shift))
            searching = false
        case 36, 76: open(files)
        case 49 where !key.inField || shelf.query.isEmpty: look()
        default:
            guard !key.inField, key.text.first?.isLetter == true || key.text.first?.isNumber == true else { return false }
            shelf.query += key.text
            searching = true
        }
        return true
    }
}
