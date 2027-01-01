import Foundation

/// Rank against both physical keyboard layouts without changing what was typed. A literal match always wins a tie.
struct CommandQuery {
    let text: String
    let alternative: String?
    private let words: [Substring]
    private let translated: [Substring]

    init(_ query: String) {
        text = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        words = text.split(whereSeparator: \.isWhitespace)
        let other = String(text.map { Self.layout[$0] ?? $0 })
        alternative = other != text && text.count >= 2 ? other : nil
        translated = alternative?.split(whereSeparator: \.isWhitespace) ?? []
    }

    private static let layout: [Character: Character] = {
        let latin = "qwertyuiop[]asdfghjkl;'zxcvbnm,."
        let russian = "йцукенгшщзхъфывапролджэячсмитьбю"
        return Dictionary(uniqueKeysWithValues: zip(latin + russian, russian + latin))
    }()

    // Initials are often typed with a mix of lookalike Cyrillic and Latin characters.
    private static let lookalikes = Dictionary(uniqueKeysWithValues: zip("авекмнорстух", "abekmhopctyx"))

    private static func folded(_ text: String) -> String {
        String(text.lowercased().map { lookalikes[$0] ?? $0 })
    }

    func rank(_ item: WorkspaceMatch) -> Int? {
        if let rank = rank(item, text, words) { return rank * 2 }
        if let alternative, let rank = rank(item, alternative, translated) { return rank * 2 + 1 }
        return nil
    }

    private func rank(_ item: WorkspaceMatch, _ term: String, _ words: [Substring]) -> Int? {
        if let range = item.title.localizedStandardRange(of: term), range.lowerBound == item.title.startIndex {
            return range.upperBound == item.title.endIndex ? 0 : 1
        }
        let tokens = item.title.split { !$0.isLetter && !$0.isNumber }
        if words.allSatisfy({ word in tokens.contains { $0.localizedStandardRange(of: word)?.lowerBound == $0.startIndex } }) {
            return 2
        }
        if words.count == 1, term.count > 1 {
            let initials = Self.folded(term)
            if tokens.count > 1, Self.folded(String(tokens.compactMap(\.first))).hasPrefix(initials) { return 3 }
            if item.keywords.contains(" ") {
                let aliases = item.keywords.split(whereSeparator: \.isWhitespace)
                if Self.folded(String(aliases.compactMap(\.first))).contains(initials) { return 5 }
            }
        }
        if words.allSatisfy({ item.title.localizedStandardContains($0) }) { return 4 }
        if !item.keywords.isEmpty && words.allSatisfy({
            item.title.localizedStandardContains($0) || item.keywords.localizedStandardContains($0)
        }) { return 5 }
        return nil
    }
}

extension WorkspaceMatch {
    /// A newly sampled program must not displace its keyboard neighbour simply because its CPU usage changed.
    static func find(_ query: String, in items: [Self]) -> [Self] {
        let query = CommandQuery(query)
        guard !query.text.isEmpty else { return items }
        var ranks = [[Self]](repeating: [], count: 12)
        for item in items {
            if let rank = query.rank(item) { ranks[rank].append(item) }
        }
        return ranks.flatMap { matches in
            matches.sorted { first, second in
                guard let a = first.program, let b = second.program else {
                    return first.program == nil && second.program != nil
                }
                let order = a.name.localizedStandardCompare(b.name)
                return order == .orderedSame ? a.id < b.id : order == .orderedAscending
            }
        }
    }

    /// Store identifiers only. Neither a calculation, a tool's argument, nor a note or clipboard entry belongs on disk here.
    var recentID: String? {
        switch id {
        case .page(.mod(let id)): "mod:\(id)"
        case .page(.settings): "settings"
        case .page(.processes(by: .memory, showing: nil)): "memory-processes"
        case .page(.apps): "apps"
        case .page(.largeFiles): "large-files"
        case .page(let page): page == page.tab?.page ? page.tab?.name : nil
        case .subscription(let id): "subscription:\(id)"
        case .addSubscription: "subscription"
        case .customise: "customise"
        case .newNote: "new-note"
        case .freeMemory: "free-memory"
        case .scan: "scan"
        case .measure: "measure"
        case .tool(let tool): tool.argument == nil ? "tool:\(tool.kind.rawValue)" : nil
        case .application(let url): "app:\(url.path)"
        case .modSwitch(let id): "switch:\(id)"
        case .quick(let mod, let index, nil): "quick:\(mod)/\(index)"
        case .quick, .result, .note, .clip: nil
        }
    }

    static func initial(_ items: [Self], recents: [String]) -> [Self] {
        var selected: Set<Destination> = []
        var results: [Self] = []
        for id in recents {
            if let match = items.first(where: { $0.recentID == id }), selected.insert(match.id).inserted {
                results.append(match)
            }
        }
        let suggestions: [Destination] = [.newNote, .page(.clipboard), .tool(Tool(kind: .screenText)), .tool(Tool(kind: .screenshot)),
                                          .tool(Tool(kind: .colour)), .measure, .customise, .page(.settings)]
        for id in suggestions where selected.insert(id).inserted {
            if let match = items.first(where: { $0.id == id }) { results.append(match) }
        }
        return results
    }

    static func tool(_ tool: Tool, on: Bool?) -> Self {
        let title: String = switch tool.kind {
        case .screenshot: String(localized: "Take a screenshot")
        case .screenText: String(localized: "Copy text from screen")
        case .colour: String(localized: "Pick a colour")
        case .screenSaver: String(localized: "Start screen saver")
        case .lock: String(localized: "Lock the screen")
        case .launch: String(localized: "Open “\(tool.title)”")
        case .shortcut: String(localized: "Run “\(tool.title)”")
        case .darkMode, .nightShift, .microphone: Self.toggleTitle(tool.title, on: on)
        default: tool.title
        }
        var keywords = tool.title + " " + tool.kind.rawValue
        if tool.kind == .screenText { keywords += " OCR text from screen текст с экрана" }
        return Self(id: .tool(tool), title: title, symbol: tool.kind.symbol, keywords: keywords)
    }

    private static func toggleTitle(_ title: String, on: Bool?) -> String {
        guard let on else { return String(localized: "Toggle \(title)") }
        return on ? String(localized: "Turn off \(title)") : String(localized: "Turn on \(title)")
    }

    static func controls(_ entry: ModMenuEntry) -> [Self] {
        var items: [Self] = []
        if let on = entry.isOn, !entry.isBusy {
            items.append(Self(id: .modSwitch(entry.id), title: toggleTitle(entry.name, on: on), symbol: "power"))
        }
        for quick in entry.quick where quick.isEnabled {
            func add(_ title: String, symbol: String? = nil, option: Int? = nil) {
                items.append(Self(id: .quick(entry.id, quick.index, option), title: title,
                                  symbol: symbol ?? quick.symbol ?? entry.symbol, keywords: entry.name + " " + quick.label,
                                  detail: entry.name))
            }
            switch quick.kind {
            case .button: add(quick.label)
            case .toggle(let on): add(toggleTitle(quick.label, on: on))
            case .picker(let options):
                for (index, option) in options.enumerated() where !option.isSelected {
                    add(String(localized: "Choose \(option.label)"), symbol: option.symbol, option: index)
                }
            }
        }
        return items
    }
}
