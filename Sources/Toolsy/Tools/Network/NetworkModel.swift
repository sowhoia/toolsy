import AppKit
import Observation

/// A test can finish after the panel was closed. Its output, unlike sampling of the live connection and sockets,
/// belongs to the user's explicit request.
@Observable
final class NetworkModel {
    let isSimulated: Bool
    private(set) var canSample = false
    private(set) var connection: Connection?
    private(set) var connectionFailed = false
    private(set) var checkedConnection = false
    private(set) var ports: [ListeningPort]?
    private(set) var history = SpeedHistory()
    private(set) var historyError: String?
    private(set) var speedError: String?
    private(set) var started: Date?
    private(set) var loaded = false
    private(set) var copied: String?

    @ObservationIgnored private let panel: PanelState
    @ObservationIgnored private let file: URL
    @ObservationIgnored private let exchange: ToolExchange
    @ObservationIgnored private let reader = ConnectionReader()
    @ObservationIgnored private let measure: @Sendable () async throws -> SpeedResult
    @ObservationIgnored private let readPorts: @Sendable ([ProcessKey]) async -> [PortBinding]
    @ObservationIgnored private var testing: Task<Void, Never>?
    @ObservationIgnored private var inspecting: Task<Void, Never>?
    @ObservationIgnored private var checkingListener: Task<Void, Never>?
    @ObservationIgnored private var feedback: Task<Void, Never>?

    init(file: URL, panel: PanelState, isSimulated: Bool, measure: (@Sendable () async throws -> SpeedResult)? = nil,
         readPorts: @escaping @Sendable ([ProcessKey]) async -> [PortBinding] = { await PortBinding.read($0) }) {
        self.file = file
        self.panel = panel
        self.isSimulated = isSimulated
        exchange = isSimulated ? .simulated : .live
        self.measure = measure ?? (isSimulated ? Self.simulatedTest : SpeedResult.measure)
        self.readPorts = readPorts
        panel.addSamplingHandler { [weak self] visible in
            self?.canSample = visible
            if !visible { self?.stopInspecting() }
        }
        if isSimulated {
            connection = Self.exampleConnection
            checkedConnection = true
            ports = Self.examplePorts
        }
        Task { [weak self] in
            do {
                let saved = try await SpeedHistory.load(from: file)
                self?.history = isSimulated && saved.results.isEmpty ? Self.exampleHistory : saved
            } catch {
                self?.historyError = String(localized: "Couldn’t read past tests. A new result will replace the history.")
            }
            self?.loaded = true
        }
    }

    var offline: Bool { checkedConnection && !connectionFailed && connection == nil }

    func watchConnection() async {
        guard canSample, !isSimulated else { return }
        while !Task.isCancelled {
            do {
                let new = try await reader.read()
                guard !Task.isCancelled else { return }
                if new != connection { connection = new }
                connectionFailed = false
            } catch {
                guard !Task.isCancelled else { return }
                connectionFailed = true
                connection = nil
            }
            checkedConnection = true
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
        }
    }

    func inspect(_ groups: [ProcessGroup]) {
        guard canSample, !isSimulated, inspecting == nil, !groups.isEmpty else { return }
        let keys = groups.filter { $0.role != .otherUser && $0.role != .toolsy }.flatMap { $0.members.map(\.key) }
        inspecting = Task { [weak self, readPorts] in
            let sockets = await readPorts(keys)
            guard let self, !Task.isCancelled else { return }
            self.ports = ListeningPort.list(sockets, in: groups) { target in
                ProcessMonitor.application(of: target).map(ProcessMonitor.canQuit) == true
            }
            self.inspecting = nil
        }
    }

    func stopInspecting() {
        inspecting?.cancel()
        inspecting = nil
        checkingListener?.cancel()
        checkingListener = nil
    }

    static var dataUse: String { String(localized: "Uses hundreds of MB, or several GB on a fast connection.") }

    func askToMeasure() {
        panel.confirm(ConfirmationRequest(title: String(localized: "Measure internet speed?"), message: Self.dataUse,
                                          icon: ToolKind.speed.symbol, confirmTitle: String(localized: "Measure"),
                                          onConfirm: { [weak self] in self?.start() }))
    }

    func start() {
        guard testing == nil, loaded else { return }
        speedError = nil
        started = .now
        testing = Task { [weak self, measure] in
            defer {
                self?.started = nil
                self?.testing = nil
            }
            do {
                let result = try await measure()
                guard let self, !Task.isCancelled else { return }
                self.history.append(result)
                do {
                    try await self.history.save(to: self.file)
                    self.historyError = nil
                } catch {
                    self.historyError = String(localized: "Couldn’t save this test. Check free space and folder permissions.")
                }
            } catch {
                guard !Task.isCancelled else { return }
                self?.speedError = String(localized: "Can’t reach the test server. Check your connection and try again.")
            }
        }
    }

    func cancel() { testing?.cancel() }

    func copy(_ text: String, from row: String) {
        do {
            try exchange.copy([text as NSString])
        } catch {
            return notice(error.localizedDescription)
        }
        copied = row
        if !isSimulated { VoiceOver.announce(String(localized: "Copied")) }
        feedback?.cancel()
        feedback = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1.4)) } catch { return }
            self?.copied = nil
        }
    }

    private func ifListening(_ port: ListeningPort, perform: @escaping () -> Void) {
        if isSimulated {
            guard ports?.contains(where: { $0.id == port.id }) == true else { return notice(String(localized: "It no longer runs.")) }
            return perform()
        }
        checkingListener?.cancel()
        checkingListener = Task {
            let current = await readPorts([port.id.process])
            guard !Task.isCancelled else { return }
            checkingListener = nil
            guard canSample, panel.dialog == nil else { return }
            guard current.contains(where: { $0.id == port.id }) else { return notice(String(localized: "It no longer runs.")) }
            perform()
        }
    }

    func open(_ port: ListeningPort) {
        ifListening(port) { [self] in
            guard !isSimulated else { return notice(port.address) }
            guard let url = URL(string: port.address) else { return }
            do {
                try exchange.open(url)
            } catch {
                notice(String(localized: "Couldn’t open the browser. Copy the address and open it manually."))
            }
        }
    }

    func show(_ port: ListeningPort) {
        ifListening(port) { [self] in
            guard !isSimulated else { return notice(port.group.name, port.address) }
            panel.push(.processes(by: .memory, showing: port.group.id))
        }
    }

    func stop(_ port: ListeningPort, actions: @autoclosure () -> ProgramActions) {
        guard let ending = port.ending else { return }
        if isSimulated {
            let name = port.group.name
            panel.confirm(ConfirmationRequest(title: String(localized: "Stop “\(name)”?"), message: port.address,
                                              confirmTitle: String(localized: "Stop"), onConfirm: { [weak self] in
                self?.ports?.removeAll { $0.id.process == port.id.process }
            }))
            return
        }
        let program = actions()
        guard let group = program.monitor.groups.first(where: { $0.id == port.group.id }),
              let member = group.members.first(where: { $0.key == port.id.process }),
              member.executable == port.member.executable, group.ending == ending else {
            return notice(String(localized: "It no longer runs."))
        }
        switch ending {
        case .quit: askToQuit(port, through: program.control)
        case .stop:
            guard group.stoppableMembers.contains(member) else { return notice(String(localized: "It no longer runs.")) }
            Task { await program.stop(member, of: group) }
        }
    }

    func askToQuit(_ port: ListeningPort, through control: ProcessControl) {
        guard !isSimulated, port.ending == .quit else { return }
        let name = port.group.name
        panel.confirm(ConfirmationRequest(
            title: String(localized: "Quit “\(name)”?"),
            message: String(localized: "“\(name)” may ask you to save changes first. Nothing is forced to close."),
            details: [port.address], icon: "xmark.circle", iconTint: .orange, confirmTitle: String(localized: "Quit"),
            onConfirm: { [weak self] in
                self?.ifListening(port) {
                    if !control.quit(port) {
                        self?.notice(String(localized: "“\(name)” couldn’t be asked to quit"), String(localized: "It may have quit already."))
                    }
                }
            }
        ))
    }

    private func notice(_ title: String, _ message: String? = nil) {
        panel.confirm(ConfirmationRequest(title: title, message: message, confirmTitle: String(localized: "OK"), cancelTitle: nil))
    }
}

// MARK: Scratch data

extension NetworkModel {
    private static var exampleConnection: Connection {
        Connection(interface: NetworkInterface(bsdName: "en0", displayName: "Wi-Fi", address: "192.168.1.24", isWiFi: true),
                   ipv4: "192.168.1.24", ipv6: "2001:db8:37::24", router: "192.168.1.1", dns: ["192.168.1.1", "1.1.1.1"])
    }

    private static var exampleHistory: SpeedHistory {
        var history = SpeedHistory()
        let rates = [274, 301, 290, 352, 320, 301, 285, 223, 278, 316, 312, 370, 339, 385, 358, 310, 309, 342, 418, 386]
        for (offset, rate) in rates.enumerated() {
            let date = Date.now.addingTimeInterval(-Double(rates.count - offset) * 3600)
            history.append(SpeedResult(date: date, download: Double(rate) * 1e6, upload: Double(rate / 3 - offset % 5 * 4) * 1e6,
                                       responsiveness: 812, latency: 14.2))
        }
        return history
    }

    nonisolated private static func simulatedTest() async throws -> SpeedResult {
        try await Task.sleep(for: .seconds(4))
        return SpeedResult(date: .now, download: 412_000_000, upload: 128_000_000, responsiveness: 934, latency: 12.6)
    }

    private static var examplePorts: [ListeningPort] {
        let programs = [(3000, "node", true), (5173, "Vite", false), (5432, "postgres", true),
                        (6379, "redis-server", true), (8080, "Python", false), (9229, "node", true)]
        return programs.enumerated().map { offset, program in
            let (port, name, local) = program
            let key = ProcessKey(pid: Int32(427 + offset), start: 1)
            let member = ProcessMember(key: key, executable: name, parent: 1, started: nil, memory: nil, cpu: 0)
            let group = ProcessGroup(id: name, name: name, memory: nil, cpu: 0, processCount: 1, canQuit: false,
                                     role: .program, members: [member])
            return ListeningPort(binding: PortBinding(id: .init(process: key, number: port), localOnly: local),
                                 group: group, member: member)
        }
    }

    #if DEBUG
    func preview(_ state: String) {
        guard isSimulated else { return }
        connection = state == "offline" ? nil : Self.exampleConnection
        ports = state == "empty" ? [] : Self.examplePorts
        history = state == "empty" ? SpeedHistory() : Self.exampleHistory
        speedError = state == "error" ? String(localized: "Can’t reach the test server. Check your connection and try again.") : nil
    }
    #endif
}
