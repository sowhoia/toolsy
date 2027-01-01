import Foundation

nonisolated struct ToolChoice: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    var detail = ""
    var running = false

    static func precedes(_ lhs: Self, _ rhs: Self) -> Bool {
        if lhs.running != rhs.running { return lhs.running }
        let order = lhs.name.localizedStandardCompare(rhs.name)
        return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
    }

    func matches(_ query: String) -> Bool {
        let terms = query.split(whereSeparator: \.isWhitespace)
        let haystack = [name, detail, id.replacingOccurrences(of: "_", with: " ")].joined(separator: " ")
        return terms.allSatisfy { haystack.localizedStandardContains(String($0)) }
    }

    /// The UUID survives a rename. Keep the label in the argument too so a cold dashboard never has to run Shortcuts.
    static func shortcuts(_ output: String) throws -> [Self] {
        try output.split(whereSeparator: \.isNewline).map { line in
            guard let split = line.range(of: " (", options: .backwards), line.last == ")",
                  let id = UUID(uuidString: String(line[split.upperBound...].dropLast())), split.lowerBound > line.startIndex else {
                throw ActionError(String(localized: "Could not read the list from Shortcuts."))
            }
            let name = String(line[..<split.lowerBound])
            return Self(id: id.uuidString + ":" + name, name: name)
        }.sorted(by: precedes)
    }

    static func shortcut(_ argument: String) -> (id: String, name: String)? {
        let parts = argument.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let id = UUID(uuidString: String(parts[0])), !parts[1].isEmpty else { return nil }
        return (id.uuidString, String(parts[1]))
    }

    static func website(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        let address = text.contains("://") ? text : "https://" + text
        guard let url = URL(string: address), ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host(), !host.isEmpty, !host.hasPrefix("."), !host.contains(".."),
              url.user == nil, url.password == nil, (url.port.map { (1...65535).contains($0) } ?? true) else { return nil }
        return url
    }

    static func target(_ argument: String) -> URL? {
        if argument.hasPrefix("/") { return URL(filePath: argument, directoryHint: .notDirectory) }
        guard let url = URL(string: argument) else { return nil }
        if url.isFileURL { return url.host().map { !$0.isEmpty } == true ? nil : url }
        return url.scheme == nil ? nil : website(argument)
    }

    private static func cityFormatter(locale: Locale) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateFormat = "VVV"
        return formatter
    }

    static func city(_ zone: TimeZone, locale: Locale = .current) -> String {
        let formatter = cityFormatter(locale: locale)
        formatter.timeZone = zone
        return formatter.string(from: .now)
    }

    @concurrent static func cities(locale: Locale = .current) async -> [Self] {
        let countries = countriesByZone(locale: locale)
        let formatter = cityFormatter(locale: locale)
        var seen = Set<String>()
        return TimeZone.knownTimeZoneIdentifiers.compactMap { id -> Self? in
            guard let zone = TimeZone(identifier: id) else { return nil }
            formatter.timeZone = zone
            let name = formatter.string(from: .now)
            let country = countries[id] ?? ""
            guard seen.insert(name + "\n" + country).inserted else { return nil }
            return Self(id: id, name: name, detail: country)
        }.sorted(by: precedes)
    }

    /// Foundation localises the exemplar city, but only ICU exposes the country a time zone belongs to.
    private static func countriesByZone(locale: Locale) -> [String: String] {
        typealias Open = @convention(c) (UnsafePointer<CChar>, UnsafeMutablePointer<Int32>) -> OpaquePointer?
        typealias Next = @convention(c) (OpaquePointer, UnsafeMutablePointer<Int32>?, UnsafeMutablePointer<Int32>) -> UnsafePointer<CChar>?
        typealias Close = @convention(c) (OpaquePointer) -> Void
        let libraries = UnsafeMutableRawPointer(bitPattern: -2)
        guard let start = dlsym(libraries, "ucal_openCountryTimeZones"),
              let advance = dlsym(libraries, "uenum_next"), let end = dlsym(libraries, "uenum_close") else { return [:] }
        let open = unsafeBitCast(start, to: Open.self), next = unsafeBitCast(advance, to: Next.self)
        let close = unsafeBitCast(end, to: Close.self)
        var result: [String: String] = [:]
        for region in Locale.Region.isoRegions {
            var status: Int32 = 0
            guard let country = locale.localizedString(forRegionCode: region.identifier),
                  let iterator = open(region.identifier, &status) else { continue }
            defer { close(iterator) }
            while let item = next(iterator, nil, &status) { result[String(cString: item)] = country }
        }
        return result
    }
}

extension Tool {
    var title: String {
        guard let argument else { return kind.name }
        switch kind {
        case .clock: return argument == "UTC" ? argument : TimeZone(identifier: argument).map { ToolChoice.city($0) } ?? argument
        case .shortcut: return ToolChoice.shortcut(argument)?.name ?? kind.name
        case .launch:
            guard let url = ToolChoice.target(argument) else { return kind.name }
            if !url.isFileURL { return url.host() ?? kind.name }
            return url.pathExtension.lowercased() == "app" ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent
        default: return kind.name
        }
    }
}
