import SwiftUI

struct ShelfFace: View {
    let span: TileSpan
    var isLive = false
    @Environment(ShelfModel.self) private var shelf
    @Environment(PanelState.self) private var panel

    var body: some View {
        Group {
            if shelf.items.isEmpty {
                ToolPlate(title: PanelTab.shelf.label, symbol: "tray.and.arrow.down",
                          note: String(localized: "Drop files"), span: span)
                    .allowsHitTesting(false)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        Image(systemName: "tray")
                        Text(PanelTab.shelf.label)
                        Spacer(minLength: 0)
                        Text(verbatim: "\(shelf.items.count)").monospacedDigit().tileSecondary()
                    }
                    .font(.tileTitle).lineLimit(1).minimumScaleFactor(0.85).allowsHitTesting(false)
                    if span.rows > 1 {
                        ForEach(shelf.items.prefix(4)) { item in
                            draggable(item) {
                                HStack(spacing: 7) {
                                    ShelfThumbnail(item: item, size: 25)
                                    Text(span.columns == 1 ? item.url.deletingPathExtension().lastPathComponent : item.name)
                                        .font(.system(size: 12, weight: .medium))
                                        .lineLimit(1).truncationMode(span.columns == 1 ? .tail : .middle)
                                    if span.columns > 1, let bytes = item.bytes {
                                        Spacer(minLength: 0)
                                        Text(Format.briefStorage(bytes)).font(.caption).monospacedDigit().tileSecondary().fixedSize()
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        Spacer(minLength: 0)
                        HStack {
                            Text(ShelfModel.size(shelf.items)).monospacedDigit().allowsHitTesting(false)
                            if span.columns > 1 {
                                Spacer(minLength: 0)
                                Label(String(localized: "Drag all"), systemImage: "square.stack.3d.up")
                                    .contentShape(.rect).shelfDrag(shelf) { isLive ? shelf.items : [] }
                                    .allowsHitTesting(isLive)
                            }
                        }
                        .font(.caption).tileSecondary()
                    } else if span.columns == 1 {
                        HStack(spacing: -20) {
                            ForEach(shelf.items.prefix(3)) { item in ShelfThumbnail(item: item, size: 42) }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(false)
                    } else {
                        HStack(spacing: 7) {
                            ForEach(shelf.items.prefix(span.columns == 2 ? 4 : 6)) { item in
                                draggable(item) { ShelfThumbnail(item: item, size: 45) }
                            }
                        }
                        .frame(maxHeight: .infinity)
                    }
                }
                .padding(Metrics.gridTilePadding)
                .frame(maxWidth: .infinity, minHeight: span.minHeight, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .background {
            if isLive && !shelf.isSimulated {
                ShelfDrop(shelf: shelf, targeted: { panel.isDropTargeted = $0 }, files: { shelf.add($0); return true })
            }
        }
        .onChange(of: panel.isVisible, initial: true) {
            if isLive { shelf.refresh() }
        }
    }

    @ViewBuilder private func draggable(_ item: ShelfItem, @ViewBuilder label: () -> some View) -> some View {
        if isLive {
            Button {
                shelf.query = ""
                shelf.select(item.id)
                panel.push(.shelf)
            } label: { label().contentShape(.rect) }
            .buttonStyle(RowButtonStyle())
            .help(item.name)
            .accessibilityLabel(item.name)
            .shelfDrag(shelf) { [item] }
        } else { label().allowsHitTesting(false) }
    }
}
