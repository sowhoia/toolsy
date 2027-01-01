#if DEBUG
import SwiftUI

extension DebugScript.Runner {
    /// dashboard previous|next sends the page shortcut. dashboard search <words> filters the catalogue.
    /// dashboard page-symbol <id> <symbol> and page-name, page-move and page-remove accept "current" for the open page.
    /// Anchors: page:<id>, page-add, page-name, page-symbol[:<symbol>], page-earlier, page-later, page-remove,
    /// page-set:work|media|system, catalogue-search, catalogue-category, gallery:<id>, option-page, option-change.
    /// Changes the dashboard through the store's API, as the editing tools do, and prints the layout.
    func dashboard(_ arguments: [String]) async throws {
        let store = app.dashboard
        let usage = ScriptError("dashboard edit|look|done|reset|print|add|remove|move|size|style|unit|deviceline|conditionline|figures|gauges|page|page-add|page-remove|page-name|page-move|page-symbol|to-page|previous|next|search")
        guard let command = arguments.first else { throw usage }
        let widget = arguments.count > 1 ? WidgetID(rawValue: arguments[1]) : nil
        let value = arguments.count > 2 ? arguments[2] : nil
        let page = widget?.rawValue == "current" ? store.page : widget?.rawValue
        let change: () -> Void
        switch command {
        case "edit": change = { store.isEditing = true }
        case "look":
            change = {
                store.isEditing = true
                store.editedPart = .look
            }
        case "figures":
            guard let style = arguments.last.flatMap(FigureStyle.init(rawValue:)) else { throw usage }
            change = { store.setFigures(style) }
        case "gauges":
            guard let style = arguments.last.flatMap(GaugeStyle.init(rawValue:)) else { throw usage }
            change = { store.setGauges(style) }
        case "done": change = { store.isEditing = false }
        case "reset": change = store.reset
        case "print": change = {}
        case "search": change = { store.catalogueQuery = arguments.dropFirst().joined(separator: " ") }
        case "previous", "next":
            let next = command == "next"
            change = { self.key(next ? "]" : "[", code: next ? 30 : 33, modifiers: [.command, .shift]) }
        case "deviceline": change = { store.setShowsDeviceLine(arguments.last == "on") }
        case "conditionline": change = { store.setShowsCondition(arguments.last == "on") }
        case "add": guard let widget else { throw usage }; change = { store.add(widget) }
        case "remove": guard let widget else { throw usage }; change = { store.remove(widget) }
        case "move":
            guard let widget, let index = value.flatMap({ Int($0) }) else { throw usage }
            change = { store.move(widget, to: index) }
        case "size":
            guard let widget, let size = value.flatMap(WidgetSize.init(rawValue:)) else { throw usage }
            change = { store.setSize(size, of: widget) }
        case "style":
            guard let widget, let style = (WidgetStyle.charts + WidgetStyle.gauges).first(where: { $0.name == value }) else { throw usage }
            change = { store.setStyle(style, of: widget) }
        case "page": guard let id = arguments.last else { throw usage }; change = { store.show(page: id) }
        case "page-add": change = { store.addPage() }
        case "page-remove": guard let page else { throw usage }; change = { store.removePage(page) }
        case "page-symbol": guard let page else { throw usage }; change = { store.setSymbol(value, ofPage: page) }
        case "page-name":
            guard let page else { throw usage }
            change = { store.setName(arguments.dropFirst(2).joined(separator: " "), ofPage: page) }
        case "page-move":
            guard let page, let index = value.flatMap({ Int($0) }) else { throw usage }
            change = { store.movePage(page, to: index) }
        case "to-page": guard let widget, let value else { throw usage }; change = { store.move(widget, toPage: value) }
        case "unit":
            guard let widget, let unit = value.flatMap(RateUnit.init(rawValue:)) else { throw usage }
            change = { store.setRateUnit(unit, of: widget) }
        default: throw usage
        }
        withAnimation(Motion.gentle, change)
        let widgets = store.widgets.map {
            [$0.id.rawValue, $0.size?.rawValue, $0.gaugeStyle?.rawValue ?? $0.chartStyle?.rawValue, $0.rateUnit?.rawValue]
                .compactMap(\.self).joined(separator: ":")
        }
        let pages = [DashboardPage.home] + store.layout.pages.map(\.id)
        say("DASHBOARD page=\(store.page) of \(pages.joined(separator: ",")) editing=\(store.isEditing) device=\(store.layout.showsDeviceLine) \(widgets.joined(separator: " "))")
        try await Task.sleep(for: .seconds(0.6))
    }
}
#endif
