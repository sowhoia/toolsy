import SwiftUI

/// The same catalogue and file icons as a launch tile. Search keeps the catalogue between openings.
@Observable
final class CommandApplications {
    private(set) var entries: [WorkspaceMatch] = []
    private(set) var error: String?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var icons: [URL: NSImage] = [:]

    func load(using calls: ActionCalls) async {
        guard !started else { return }
        started = true
        do {
            var seen: Set<URL> = []
            entries = try await calls.applications().compactMap { app in
                guard let url = URL(string: app.id), url.isFileURL, seen.insert(url).inserted else { return nil }
                return WorkspaceMatch(id: .application(url), title: app.name, symbol: "app",
                                      keywords: url.deletingPathExtension().lastPathComponent)
            }
            error = nil
        } catch {
            started = false
            self.error = error.localizedDescription
        }
    }

    func icon(_ url: URL, using calls: ActionCalls) async -> NSImage? {
        if let image = icons[url] { return image }
        let image = await calls.icon(url)
        icons[url] = image
        return image
    }
}

struct CommandAppIcon: View {
    let url: URL
    @Environment(CommandApplications.self) private var applications
    @Environment(SystemActions.self) private var actions
    @State private var icon: NSImage?

    var body: some View {
        ProgramIcon(image: icon, role: .app)
            .task(id: url) { icon = await applications.icon(url, using: actions.calls) }
    }
}
