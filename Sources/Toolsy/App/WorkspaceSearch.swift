import SwiftUI

/// An identity survives a new process sample or a translated title. Execution always resolves the current match.
struct WorkspaceMatch: Identifiable {
    enum Destination: Hashable {
        case page(PanelPage)
        case addSubscription
        case subscription(UUID)
        case customise, newNote, freeMemory, scan, measure
        case tool(Tool), modSwitch(String), quick(String, Int, Int?)
        case application(URL), clip(String), note(String), result(String)
    }

    let id: Destination
    let title: String
    let symbol: String
    var keywords = ""
    var detail = ""
    var shortcut: String?
    var program: ProcessGroup?
    var choose: (() -> Void)?

    var hotKey: HotKeyAction? {
        switch id {
        case .page(.shelf): .shelf
        case .newNote: .note
        case .tool(let tool): HotKeyAction.allCases.first { $0.tool == tool }
        default: nil
        }
    }

    var isAnswer: Bool {
        if case .result = id { return true }
        return false
    }

    /// The user's own words, unlike the name of something, are read from the start.
    var isText: Bool {
        switch id {
        case .clip: symbol != ClipKind.files.symbol
        case .note: true
        default: false
        }
    }

    func rowHeight(window: Bool) -> CGFloat {
        if isAnswer { return window ? 76 : 64 }
        return window ? 41 : detail.isEmpty ? 37 : 43
    }

    var verb: String {
        switch id {
        case .clip, .result: String(localized: "Copy")
        case .quick, .modSwitch, .tool, .scan, .measure, .freeMemory: String(localized: "Run")
        case .newNote, .addSubscription: String(localized: "Create")
        default: String(localized: "Open")
        }
    }

    var section: String {
        switch id {
        case .subscription: PanelTab.subscriptions.label
        case .result: String(localized: "Calculator")
        case .application: String(localized: "Apps")
        case .clip: ToolKind.clipboard.name
        case .note: ToolKind.notes.name
        case .page(.mod), .modSwitch, .quick: String(localized: "Mods")
        case .page where program != nil: PanelTab.processes.label
        case .page(let page) where page == page.tab?.page || page == .settings: String(localized: "Pages")
        default: String(localized: "Actions")
        }
    }

    static func pages(canAdd: Bool) -> [Self] {
        var items = PanelTab.allCases.map { tab in
            Self(id: .page(tab.page), title: tab.label, symbol: tab.symbol,
                 keywords: tab.name + " " + tab.searchTerms, shortcut: tab.digit.map { "⌘\($0)" })
        }
        items.append(Self(id: .page(.settings), title: String(localized: "Settings"), symbol: "gearshape",
                          keywords: "settings", shortcut: "⌘,"))
        items.append(Self(id: .page(.apps), title: String(localized: "Apps"), symbol: "app.dashed", keywords: "uninstall apps"))
        items.append(Self(id: .page(.largeFiles), title: String(localized: "Large Files"), symbol: "doc", keywords: "large files"))
        if canAdd {
            items.append(Self(id: .addSubscription, title: String(localized: "Add Subscription"), symbol: "plus",
                              keywords: "add subscription"))
        }
        items.append(Self(id: .page(.processes(by: .memory)), title: String(localized: "Show Processes by Memory"),
                          symbol: "memorychip", keywords: "RAM memory"))
        items.append(Self(id: .customise, title: String(localized: "Customise Widgets"), symbol: "slider.horizontal.3",
                          keywords: "widgets"))
        return items
    }

    static func subscription(_ item: Subscription, today: BillingDay) -> Self {
        let date = item.nextPayment(from: today)?.label(relativeTo: today)
        let detail = [date ?? (item.isPaused ? String(localized: "Paused") : nil), item.price].compactMap(\.self)
        return Self(id: .subscription(item.id), title: item.name, symbol: PanelTab.subscriptions.symbol,
                    keywords: item.currency, detail: detail.joined(separator: " · "))
    }

    static func process(_ group: ProcessGroup) -> Self {
        Self(id: .page(.processes(showing: group.id)), title: group.name, symbol: PanelTab.processes.symbol,
             keywords: group.interpreter ?? "", program: group)
    }
}

private extension PanelTab {
    var searchTerms: String {
        switch self {
        case .home: String(localized: "Activity") + " CPU GPU dashboard"
        case .mac: String(localized: "Battery") + " Mac health"
        case .processes: String(localized: "CPU") + " " + String(localized: "Energy")
        case .cleanUp: String(localized: "Disk") + " " + String(localized: "Cached files") + " storage disk cache"
        case .protection:
            [String(localized: "Quick scan"), String(localized: "Scan files"), String(localized: "macOS protections"),
             "ClamAV Gatekeeper SIP FileVault antivirus"].joined(separator: " ")
        case .clipboard: "copy paste history"
        case .shelf: "files AirDrop"
        case .notes: "text"
        case .network: [ToolKind.speed.name, ToolKind.ports.name, ToolKind.devices.name, "Wi-Fi Bluetooth"].joined(separator: " ")
        case .subscriptions:
            [String(localized: "Next payment"), String(localized: "Reminder"), String(localized: "Calendar"),
             String(localized: "Payment forecast"), "calendar"].joined(separator: " ")
        case .widgets: String(localized: "Mods") + " mods"
        }
    }
}

struct WorkspaceSearch: View {
    @Environment(PanelState.self) private var panel
    @Environment(SubscriptionStore.self) private var store
    @Environment(ModsModel.self) private var mods
    @Environment(ProcessMonitor.self) private var monitor
    @Environment(DashboardStore.self) private var dashboard
    @Environment(AppSettings.self) private var settings
    @Environment(HotKeys.self) private var keys
    @Environment(CommandApplications.self) private var applications
    @Environment(ClipboardModel.self) private var clipboard
    @Environment(NotesModel.self) private var notes
    @Environment(NetworkModel.self) private var network
    @Environment(SystemActions.self) private var actions
    @Environment(MemoryOptimizer.self) private var memory
    @Environment(CleanUpModel.self) private var cleanUp
    @FocusState private var focused: Bool
    @State private var selection: WorkspaceMatch.Destination?
    @State private var texts = Texts()

    /// What was found in the clipboard and the notes, and for which words.
    private struct Texts {
        var query = ""
        var matches: [WorkspaceMatch] = []

        /// The search is a moment behind the typing. Until it is done, what still fits stays.
        func shown(for current: String) -> [WorkspaceMatch] {
            current == query ? matches : matches.filter { $0.title.localizedStandardContains(current) }
        }
    }

    let close: () -> Void
    let edit: (Subscription) -> Void

    private var matches: [WorkspaceMatch] {
        let query = CommandQuery(panel.searchQuery)
        var items = WorkspaceMatch.pages(canAdd: store.readError == nil)
        items.append(WorkspaceMatch(id: .newNote, title: HotKeyAction.note.title, symbol: HotKeyAction.note.symbol,
                                    keywords: "new note"))
        if !memory.isBusy {
            items.append(WorkspaceMatch(id: .freeMemory, title: String(localized: "Free Up Memory"), symbol: "memorychip",
                                        keywords: "free memory RAM"))
        }
        if !cleanUp.isBusy {
            items.append(WorkspaceMatch(id: .scan, title: String(localized: "Scan for caches"), symbol: "sparkles",
                                        keywords: PanelTab.cleanUp.label + " clean up scan"))
        }
        if network.started == nil, network.loaded {
            items.append(WorkspaceMatch(id: .measure, title: String(localized: "Run speed test"), symbol: ToolKind.speed.symbol,
                                        keywords: ToolKind.speed.name + " speed test"))
        }
        let configured = dashboard.layout.allWidgets.compactMap(\.id.tool).filter { $0.kind.needsArgument }
        let tools = ToolKind.allCases.filter { !$0.needsArgument }.map { Tool(kind: $0) } + configured
        for tool in tools where tool.kind.behaviour == .acts || tool.kind.behaviour == .switches {
            if !actions.disabled(tool) { items.append(.tool(tool, on: actions.isOn(tool))) }
        }
        for mod in mods.arrangedMods where mods.isOnDashboard(mod) || !mods.preferences.isHidden(mod.id) {
            let look = mods.appearance(of: mod)
            items.append(WorkspaceMatch(id: .page(.mod(mod.id)), title: look.name, symbol: look.symbol, keywords: look.originalName))
        }
        items += mods.menuEntries.flatMap(WorkspaceMatch.controls)
        items += store.subscriptions.map { .subscription($0, today: store.today) }
        items += applications.entries
        guard !query.text.isEmpty else { return WorkspaceMatch.initial(items, recents: settings.recentCommands) }
        if actions.simulation == nil {
            items += monitor.groups.map(WorkspaceMatch.process)
        } else {
            items += ["Safari", "Music", "Mail"].map {
                .process(ProcessGroup(id: $0, name: $0, icon: nil, cpu: 0.2, processCount: 1, canQuit: false))
            }
        }
        var found = WorkspaceMatch.find(query.text, in: items)
        if let answer = CommandCalculator.result(query.text) {
            found.insert(WorkspaceMatch(id: .result(answer), title: answer, symbol: "equal"), at: 0)
        }
        return found + texts.shown(for: query.text)
    }

    /// Everything that was copied or written can be a lot to read between two letters.
    private func findTexts() async {
        let query = CommandQuery(panel.searchQuery)
        var found: [WorkspaceMatch] = [], seen: Set<WorkspaceMatch.Destination> = []
        for term in [query.text, query.alternative].compactMap({ $0 }) where !term.isEmpty {
            for clip in await clipboard.matches(term) where seen.insert(.clip(clip.id)).inserted {
                found.append(WorkspaceMatch(id: .clip(clip.id), title: clip.title, symbol: clip.symbol,
                                            detail: clip.detail, choose: clip.choose))
            }
            for note in await notes.matches(term) where seen.insert(.note(note.id)).inserted {
                found.append(WorkspaceMatch(id: .note(note.id), title: note.title, symbol: note.symbol,
                                            detail: note.detail, choose: note.choose))
            }
        }
        if !Task.isCancelled { texts = Texts(query: query.text, matches: found) }
    }

    var body: some View {
        let results = matches
        Group {
            if panel.isExpanded {
                GeometryReader { proxy in
                    ZStack(alignment: .top) {
                        Color.black.opacity(0.42).ignoresSafeArea().onTapGesture(perform: close).accessibilityHidden(true)
                        palette(results)
                            .frame(width: 592)
                            .panelGlass(radius: 21)
                            .overlay { RoundedRectangle(cornerRadius: 21).strokeBorder(Color.ink.opacity(0.12), lineWidth: 1) }
                            .background {
                                RoundedRectangle(cornerRadius: 21).fill(.black.opacity(0.24)).blur(radius: 28).offset(y: 14)
                            }
                            // Typing should never move the field under the pointer.
                            .padding(.top, max(16, (proxy.size.height - 490) * 0.36))
                            .padding(.bottom, 16)
                    }
                }
            } else {
                palette(results)
                    .frame(maxHeight: max(0, panel.maxHeight - 2 * Metrics.panelPadding))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .onAppear {
            focused = true
            if actions.simulation == nil { monitor.start(for: .cpu) }
        }
        .onDisappear { if actions.simulation == nil { monitor.stop(for: .cpu) } }
        .task { await applications.load(using: actions.calls) }
        .task(id: panel.searchQuery) { await findTexts() }
    }

    private func palette(_ results: [WorkspaceMatch]) -> some View {
        @Bindable var panel = panel
        let window = panel.isExpanded
        let index = results.firstIndex { $0.id == selection } ?? results.indices.first
        let height = results.isEmpty ? 136 : results.prefix(window ? 9 : 8).reduce(CGFloat(12)) { $0 + $1.rowHeight(window: window) }
        return VStack(spacing: 0) {
            HStack(spacing: 11) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField(String(localized: "Search Toolsy"), text: $panel.searchQuery, prompt: Text(verbatim: ""))
                    .textFieldStyle(.plain)
                    .tint(.ink)
                    .placeholder(String(localized: "Search Toolsy"), shown: panel.searchQuery.isEmpty)
                    .focused($focused)
                    .onSubmit(submit)
                    .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                        guard let index else { return .ignored }
                        let next = press.key == .downArrow ? index + 1 : index - 1
                        selection = results[(next + results.count) % results.count].id
                        return .handled
                    }
                    .debugAnchor("search-query")
                if !panel.searchQuery.isEmpty {
                    RowEndButton(label: String(localized: "Clear the search")) { panel.searchQuery = ""; focused = true }
                        .debugAnchor("search-clear")
                }
                Button { panel.escapeSearch(); focused = true } label: { Text(verbatim: "esc").shortcutLabel() }
                    .buttonStyle(RowButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel(panel.searchQuery.isEmpty ? String(localized: "Close") : String(localized: "Clear the search"))
                    .debugAnchor("search-close")
            }
            .font(.system(size: window ? 19 : 17, weight: .medium))
            .padding(.horizontal, window ? 22 : Metrics.gridTilePadding)
            .frame(height: window ? 60 : 46)
            Hairline()
            if let error = applications.error { InlineBanner(error) }
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { offset, item in
                            row(item, selected: index == offset)
                                .debugAnchor("search-result:\(offset)")
                                .id(item.id)
                        }
                    }
                    .padding(.horizontal, window ? 10 : 0)
                    .padding(.vertical, 6)
                }
                .scrollBounceBehavior(.basedOnSize)
                .overlay {
                    if results.isEmpty {
                        EmptyState(String(localized: "Nothing found"), symbol: "magnifyingglass",
                                   message: String(localized: "Try an app, a command or a calculation."))
                    }
                }
                .onChange(of: panel.searchQuery) {
                    selection = nil
                    if let first = results.first { reader.scrollTo(first.id, anchor: .top) }
                }
                .onChange(of: selection) {
                    if let selection { reader.scrollTo(selection) }
                }
                .onChange(of: results.map(\.id)) { _, ids in
                    if let selection, !ids.contains(selection) {
                        self.selection = nil
                        if let first = ids.first { reader.scrollTo(first, anchor: .top) }
                    }
                }
            }
            .frame(idealHeight: height, maxHeight: height)
            if let index {
                Hairline()
                HStack(spacing: 6) {
                    if results.count > 1 {
                        Text(verbatim: "↑").shortcutLabel()
                        Text(verbatim: "↓").shortcutLabel()
                        Text("Navigate").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(results[index].verb)
                    Text(verbatim: "↵").shortcutLabel()
                }
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, window ? 22 : Metrics.gridTilePadding)
                .frame(height: window ? 46 : 38)
                .accessibilityHidden(true)
            }
        }
    }

    /// What was typed stands out in a text that was found by it.
    private func marked(_ text: String, in item: WorkspaceMatch) -> AttributedString {
        var result = AttributedString(text)
        guard item.isText else { return result }
        for word in panel.searchQuery.split(whereSeparator: \.isWhitespace) {
            if let found = result.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) {
                result[found].inlinePresentationIntent = .stronglyEmphasized
            }
        }
        return result
    }

    private func row(_ item: WorkspaceMatch, selected: Bool) -> some View {
        let window = panel.isExpanded
        return Button { open(item) } label: {
            HStack(spacing: window ? 12 : 9) {
                if let program = item.program {
                    ProgramIcon(image: program.icon, role: program.role)
                } else if case .application(let url) = item.id {
                    CommandAppIcon(url: url)
                } else {
                    SymbolImage(item.symbol, renderingMode: .monochrome)
                        .frame(width: 20)
                        .foregroundStyle(selected ? .primary : .secondary)
                }
                VStack(alignment: .leading, spacing: 1) {
                    if item.isAnswer {
                        Text(verbatim: item.title)
                            .font(.system(size: window ? 32 : 26, weight: .semibold).monospacedDigit())
                            .minimumScaleFactor(0.55).lineLimit(1)
                    } else {
                        Text(marked(item.title, in: item)).lineLimit(1).truncationMode(item.isText ? .tail : .middle)
                    }
                    if !item.detail.isEmpty {
                        Text(marked(item.detail, in: item)).font(.caption.monospacedDigit()).tileSecondary().lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if window {
                    if let action = item.hotKey, !keys.refused.contains(action), let key = keys.bindings[action] {
                        Text(verbatim: key.caps.joined()).shortcutLabel()
                    } else if let shortcut = item.shortcut {
                        Text(verbatim: shortcut).shortcutLabel()
                    }
                }
                Text(item.section).font(.caption).tileSecondary().lineLimit(1).fixedSize()
            }
            .font(.system(size: window ? 14 : 13, weight: .medium))
            .padding(.horizontal, Metrics.gridTilePadding)
            .frame(height: item.rowHeight(window: window))
        }
        .buttonStyle(WorkspaceRowStyle(selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(item.verb)
        .help([item.title, item.detail].filter { !$0.isEmpty }.joined(separator: "\n"))
    }

    /// Resolve the destination at Return, including when a program has just exited.
    private func submit() {
        let results = matches
        if let selection {
            if let item = results.first(where: { $0.id == selection }) { open(item) }
        } else if let first = results.first { open(first) }
    }

    private func open(_ item: WorkspaceMatch) {
        close()
        if let id = item.recentID { settings.remember(id) }
        switch item.id {
        case .page(let page):
            if page == .settings { panel.show(page) } else { panel.push(page) }
        case .customise:
            panel.select(panel.isExpanded ? .widgets : .home)
            dashboard.isEditing = true
        case .addSubscription:
            panel.push(.subscriptions)
            edit(.draft(on: store.today))
        case .subscription(let id):
            guard let item = store.subscriptions.first(where: { $0.id == id }) else { return }
            if let next = item.nextPayment(from: store.today) {
                panel.push(.payment(next))
            } else {
                panel.push(.subscriptions)
                edit(item)
            }
        case .tool(let tool): actions.use(tool)
        case .newNote: notes.add("")
        case .freeMemory:
            panel.push(.optimize)
            memory.optimize()
        case .scan:
            panel.push(.cleanUp)
            cleanUp.scan()
        case .measure:
            panel.push(.network)
            network.askToMeasure()
        case .application(let url): actions.use(Tool(kind: .launch, argument: url.absoluteString))
        case .result(let answer):
            do {
                try actions.calls.copy(answer)
                actions.calls.hud(String(localized: "Copied"), "checkmark")
                panel.stepAside()
            } catch {
                panel.confirm(ConfirmationRequest(title: error.localizedDescription, confirmTitle: String(localized: "OK"), cancelTitle: nil))
            }
        case .modSwitch(let id):
            guard let mod = mods.mod(id: id), mods.canSwitch(mod) else { return }
            mods.switchFromMenu(mod)
        case .quick(let id, let index, let option):
            useQuickControl(of: id, index: index, option: option, title: item.title)
        case .note, .clip: item.choose?()
        }
    }

    private func useQuickControl(of id: String, index: Int, option: Int?, title: String) {
        guard let mod = mods.mod(id: id), mod.manifest.quick.indices.contains(index) else { return }
        let run = { mods.useQuickControl(at: index, option: option, of: mod) }
        if case .button(let button) = mod.manifest.quick[index].kind {
            if actions.simulation != nil, button.copy != nil || button.open != nil {
                if let template = button.copy { actions.simulation?.clipboard = mod.render(template) }
                if let link = button.open { actions.simulation?.lastOpened = URL(string: link) }
                return
            }
            if button.style == .destructive, button.confirm == nil {
                panel.confirm(ConfirmationRequest(title: title, message: mods.appearance(of: mod).name, confirmTitle: title,
                                                  isDestructive: true, onConfirm: run))
                return
            }
        }
        run()
    }
}

extension Text {
    func shortcutLabel() -> some View {
        font(.system(size: 12, weight: .medium, design: .rounded))
            .tileSecondary()
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Color.primary.opacity(0.065), in: .rect(cornerRadius: 5))
            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75) }
    }
}
