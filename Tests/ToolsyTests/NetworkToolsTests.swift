import Darwin
import Foundation
import Synchronization
import Testing
@testable import Toolsy

@MainActor
struct NetworkToolsTests {
    private var folder: URL {
        FileManager.default.temporaryDirectory.appending(path: "ToolsyNetwork-\(UUID())", directoryHint: .isDirectory)
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw CancellationError()
    }

    @Test func readsBitsMillisecondsAndRoundTripsFromTheAppleReport() throws {
        let data = Data(#"{"dl_throughput":385300000,"ul_throughput":107900000,"base_rtt":11.4,"responsiveness":972.1}"#.utf8)
        let now = Date.now
        var result = try SpeedResult.parse(data, at: now)
        #expect(result == SpeedResult(date: now, download: 385_300_000, upload: 107_900_000, responsiveness: 972.1, latency: 11.4))
        for (rate, use) in [(25_000_000.0, SpeedResult.Use.ultraHD), (24_999_999, .hd), (5_000_000, .hd),
                            (1_000_000, .browsing), (999_999, .messaging)] {
            result.download = rate
            #expect(result.suitableFor == use)
        }
    }

    @Test func noResultFromAnErrorOrAnIncompleteReport() {
        for report in [#"{"error_code":-1009}"#, #"{"dl_throughput":1,"ul_throughput":2,"base_rtt":3}"#,
                       #"{"dl_throughput":0,"ul_throughput":2,"base_rtt":3,"responsiveness":4}"#,
                       #"{"dl_throughput":1,"ul_throughput":2,"base_rtt":3,"responsiveness":4,"error_code":-1}"#] {
            #expect(throws: (any Error).self) { try SpeedResult.parse(Data(report.utf8)) }
        }
    }

    @Test func newestThirtyResultsSurviveRelaunchInOrder() async throws {
        let root = folder, file = root.appending(path: "SpeedTests.json")
        defer { try? FileManager.default.removeItem(at: root) }
        var history = try await SpeedHistory.load(from: file)
        #expect(history.results.isEmpty)
        for i in 1...35 {
            history.append(SpeedResult(date: .now, download: Double(i), upload: 1, responsiveness: 260, latency: 16))
        }
        try await history.save(to: file)
        let saved = try await SpeedHistory.load(from: file)
        #expect(saved == history)
        #expect(saved.results.map(\.download) == (6...35).map(Double.init))
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))
        #expect(attributes[.posixPermissions] as? Int == 0o600)
    }

    @Test func readingDamagedAndNewerHistoriesLeavesThemAlone() async throws {
        let root = folder, file = root.appending(path: "SpeedTests.json")
        defer { try? FileManager.default.removeItem(at: root) }
        for text in ["{", #"{"version":2,"results":[]}"#] {
            let original = Data(text.utf8)
            try ToolFile.write(original, to: file, replacing: true)
            let model = NetworkModel(file: file, panel: PanelState(announce: { _ in }), isSimulated: true)
            try await waitFor { model.loaded }
            #expect(model.history.results.isEmpty)
            #expect(model.historyError != nil)
            #expect(try Data(contentsOf: file) == original)
        }
    }

    @Test func tileAsksBeforeStartingAndCancellationNeverRecordsASample() async throws {
        let root = folder, file = root.appending(path: "SpeedTests.json")
        defer { try? FileManager.default.removeItem(at: root) }
        let panel = PanelState(announce: { _ in })
        let model = NetworkModel(file: file, panel: panel, isSimulated: true)
        try await waitFor { model.loaded }
        let history = model.history
        model.askToMeasure()
        #expect(panel.dialog?.message == NetworkModel.dataUse)
        #expect(model.started == nil)
        panel.dismissDialog(confirmed: false)
        #expect(model.started == nil)
        model.askToMeasure()
        panel.dismissDialog(confirmed: true)
        #expect(model.started != nil)
        model.cancel()
        try await waitFor { model.started == nil }
        #expect(model.history == history)
        #expect(model.speedError == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
    }

    @Test func aTestFinishesOnceEvenIfThePanelCloses() async throws {
        let root = folder, file = root.appending(path: "SpeedTests.json")
        defer { try? FileManager.default.removeItem(at: root) }
        let panel = PanelState(announce: { _ in })
        let sample = SpeedResult(date: .now, download: 49_000_000, upload: 15_000_000, responsiveness: 510, latency: 9.4)
        let model = NetworkModel(file: file, panel: panel, isSimulated: true, measure: { sample })
        try await waitFor { model.loaded }
        let count = model.history.results.count
        panel.setVisible(true)
        model.start()
        model.start()
        panel.setVisible(false)
        try await waitFor { model.started == nil }
        #expect(!model.canSample)
        #expect(model.history.results.count == count + 1)
        #expect(model.history.results.last == sample)
        #expect(try await SpeedHistory.load(from: file) == model.history)
    }

    @Test func aFailureKeepsThePreviousReading() async throws {
        let model = NetworkModel(file: folder.appending(path: "SpeedTests.json"), panel: PanelState(announce: { _ in }),
                                 isSimulated: true, measure: { throw URLError(.timedOut) })
        try await waitFor { model.loaded }
        let history = model.history
        model.start()
        try await waitFor { model.started == nil }
        #expect(model.history == history)
        #expect(model.speedError != nil)
    }

    @Test func connectionUsesMatchingRouteAndBothAddresses() throws {
        var names = InterfaceNames(read: { ["en5": "iPhone USB"] })
        var values: [String: [String: Any]] = [
            "State:/Network/Global/IPv4": ["PrimaryInterface": "utun4", "Router": "10.0.1.1"],
            "State:/Network/Global/IPv6": ["PrimaryInterface": "en5", "Router": "fe80::1"],
            "State:/Network/Global/DNS": ["ServerAddresses": ["10.0.1.1", "2001:db8::53"]],
            "State:/Network/Interface/utun4/IPv4": ["Addresses": ["10.0.1.2"]],
            "State:/Network/Interface/utun4/IPv6": ["Addresses": ["fe80::10", "2001:db8::2"]]
        ]
        let route = try #require(try Connection.read(names: &names, snapshot: values))
        #expect(route.interface.displayName == "VPN")
        #expect(route.ipv4 == "10.0.1.2")
        #expect(route.ipv6 == "2001:db8::2")
        #expect(route.router == "10.0.1.1")
        #expect(route.dns == ["10.0.1.1", "2001:db8::53"])
        values.removeValue(forKey: "State:/Network/Global/IPv4")
        let phone = try #require(try Connection.read(names: &names, snapshot: values))
        #expect(phone.interface.displayName == "iPhone USB")
        #expect(phone.router == "fe80::1")
        #expect(try Connection.read(names: &names, snapshot: [:]) == nil)
        #expect(throws: CocoaError.self) { try Connection.read(names: &names, snapshot: nil) }
    }

    @Test func onlyLoopbackBindingsArePrivateToThisMac() throws {
        for (ip, family, local) in [("::1", AF_INET6, true), ("::", AF_INET6, false), ("::ffff:127.1.2.3", AF_INET6, true),
                                    ("::ffff:192.0.2.1", AF_INET6, false), ("::127.0.0.1", AF_INET, true),
                                    ("::192.168.0.1", AF_INET, false), ("::", AF_INET, false), ("2001:db8::1", AF_INET6, false)] {
            var bytes = in6_addr()
            try #require(inet_pton(AF_INET6, ip, &bytes) == 1)
            #expect(PortBinding.isLoopback(family: family, address: bytes) == local)
        }
    }

    @Test func bindingsMergeByOwnerAndPortWithoutHidingNetworkAccess() async {
        let first = ProcessKey(pid: 20, start: 1), second = ProcessKey(pid: 30, start: 2)
        let ports = await PortBinding.read([second, first]) { key in
            let binding = PortBinding.ID(process: key, number: 8080)
            if key == second { return [PortBinding(id: binding, localOnly: true)] }
            return [PortBinding(id: binding, localOnly: false), PortBinding(id: binding, localOnly: true),
                    PortBinding(id: .init(process: key, number: 3000), localOnly: true)]
        }
        #expect(ports.map(\.id.number) == [3000, 8080, 8080])
        #expect(ports.map(\.id.process) == [first, first, second])
        #expect(ports.map(\.localOnly) == [true, false, true])
    }

    @Test func aListeningHelperDoesNotOfferToQuitItsGroupOwner() throws {
        let mac = MadeUpMac()
        mac.start(100, "Editor")
        let helper = mac.start(101, "Helper", from: 100)
        let group = mac.group("/Applications/Editor.app", 100, 101, role: .app, application: 100)
        let binding = PortBinding(id: .init(process: helper, number: 3000), localOnly: true)
        let port = try #require(ListeningPort.list([binding], in: [group]).first)
        #expect(port.ending == nil)
    }

    enum Change: CaseIterable { case none, cancelled, closedPort, exited, reusedPID, changedProgram, lostApplication }

    @Test(arguments: Change.allCases)
    func quittingASecondInstanceChecksTheListenerAgainAfterConfirmation(_ change: Change) async throws {
        let mac = MadeUpMac(), application = MadeUpMac.App()
        mac.start(100, "Editor")
        let listener = mac.start(101, "Editor")
        let group = mac.group("/Applications/Editor.app", 100, 101, role: .app, application: 100)
        mac.applications[group.id] = application
        let binding = PortBinding(id: .init(process: listener, number: 3000), localOnly: true)
        let ports = ListeningPort.list([binding], in: [group]) { $0.applicationPID == listener.pid }
        let port = try #require(ports.first)
        #expect(port.group.applicationPID == listener.pid)
        #expect(port.ending == .quit)
        let panel = PanelState(announce: { _ in })
        let listening = Mutex(true)
        let model = NetworkModel(file: folder.appending(path: "SpeedTests.json"), panel: panel, isSimulated: false,
                                 readPorts: { keys in keys == [listener] && listening.withLock { $0 } ? [binding] : [] })
        panel.setVisible(true)
        model.askToQuit(port, through: ProcessControl(dataRoot: folder, calls: mac))
        #expect(panel.dialog?.details == [port.address])
        #expect(application.requests.isEmpty)
        switch change {
        case .none, .cancelled: break
        case .closedPort: listening.withLock { $0 = false }
        case .exited: mac.end(listener.pid)
        case .reusedPID: mac.start(listener.pid, "Editor")
        case .changedProgram: mac.finishExec(listener.pid, "Other")
        case .lostApplication: mac.applications[group.id] = nil
        }
        panel.dismissDialog(confirmed: change != .cancelled)
        if change != .cancelled { try await waitFor { !application.requests.isEmpty || panel.dialog != nil } }
        #expect(application.requests == (change == .none ? [.quit] : []))
        #expect(mac.signals.isEmpty)
    }

    @Test func closingThePageCancelsAPendingListenerCheck() async throws {
        let panel = PanelState(announce: { _ in })
        let preview = NetworkModel(file: folder.appending(path: "SpeedTests.json"), panel: panel, isSimulated: true)
        let port = try #require(preview.ports?.first)
        let started = Mutex(false), cancelled = Mutex(false)
        let model = NetworkModel(file: folder.appending(path: "SpeedTests.json"), panel: panel, isSimulated: false,
                                 readPorts: { _ in
            started.withLock { $0 = true }
            do { try await Task.sleep(for: .seconds(10)) } catch { cancelled.withLock { $0 = true } }
            return []
        })
        panel.setVisible(true)
        model.show(port)
        try await waitFor { started.withLock { $0 } }
        model.stopInspecting()
        try await waitFor { cancelled.withLock { $0 } }
        #expect(panel.dialog == nil)
    }

    @Test func simulatedPortsMatchByNumberProgramAndServiceAndOnlyStopAfterConfirmation() throws {
        let panel = PanelState(announce: { _ in })
        let model = NetworkModel(file: folder.appending(path: "SpeedTests.json"), panel: panel, isSimulated: true)
        let port = try #require(model.ports?.first(where: { $0.number == 5432 }))
        #expect(port.matches("54"))
        #expect(port.matches("POSTGrEs"))
        #expect(port.matches("sql"))
        #expect(!port.matches("6379"))
        #expect(port.address == "http://localhost:5432")
        model.copy(port.address, from: "port")
        #expect(model.copied == "port")
        var changed = port.group
        changed.members[0].key.start += 1
        #expect(ListeningPort.list([port.binding], in: [changed]).isEmpty)
        model.open(port)
        #expect(panel.dialog?.title == port.address)
        panel.dismissDialog(confirmed: true)
        model.show(port)
        #expect(panel.dialog?.title == port.group.name)
        panel.dismissDialog(confirmed: true)
        func live() -> ProgramActions { fatalError("Simulated ports must not access process controls") }
        model.stop(port, actions: live())
        panel.dismissDialog(confirmed: false)
        #expect(model.ports?.contains { $0.id == port.id } == true)
        model.stop(port, actions: live())
        panel.dismissDialog(confirmed: true)
        #expect(model.ports?.contains { $0.id == port.id } == false)
        let remaining = try #require(model.ports)
        #expect(PortList.returnTarget(in: remaining, selection: port.id, inField: true) == nil)
        #expect(PortList.returnTarget(in: remaining, selection: nil, inField: true)?.id == remaining.first?.id)
        model.open(port)
        #expect(panel.dialog?.title == String(localized: "It no longer runs."))
        panel.dismissDialog(confirmed: true)
        model.show(port)
        #expect(panel.dialog?.title == String(localized: "It no longer runs."))
    }

    @Test func connectedBatteriesOnlyWithMissingPartsAndDuplicates() throws {
        let data = Data("""
        {"SPBluetoothDataType":[{
          "device_connected":[
            {"Buds":{"device_address":"AB-CD-EF-01-23-45","device_batteryLevelLeft":"73%",
                     "device_batteryLevelRight":"54 %","device_batteryLevelCase":"9%","device_batteryLevelMain":60}},
            {"Headphones":{"device_batteryLevelRight":"0%","device_batteryLevelLeft":"invalid"}},
            {"Mouse":{"device_batteryLevelMain":"36%"}},
            {"No battery":{"device_batteryLevelMain":111}}
          ],
          "device_not_connected":[{"Other":{"device_batteryLevelMain":"5%"}}]
        }]}
        """.utf8)
        let bluetooth = try DeviceBattery.parse(data)
        #expect(bluetooth.incomplete)
        let hid = [
            DeviceBattery(name: "Other name", address: "ab:cd:ef:01:23:45", levels: [.init(id: .main, percent: 55)]),
            DeviceBattery(name: "Mouse", levels: [.init(id: .main, percent: 36)]),
            DeviceBattery(name: "Keyboard", levels: [.init(id: .main, percent: 15)])
        ].compactMap { $0 }
        let all = DeviceBattery.merge(bluetooth.devices, hid)
        #expect(all.map(\.name) == ["Headphones", "Buds", "Keyboard", "Mouse"])
        #expect(all.map(\.lowest) == [0, 9, 15, 36])
        #expect(all[1].levels.map(\.id) == [.left, .right, .chargingCase])
        #expect(all[1].levels.map(\.percent) == [73, 54, 9])
        let empty = try DeviceBattery.parse(Data(#"{"SPBluetoothDataType":[{}]}"#.utf8))
        #expect(empty.devices.isEmpty && !empty.incomplete)
        let invalid = Data(#"{"SPBluetoothDataType":[{"device_connected":[{"Mouse":{"device_batteryLevelMain":"invalid"}}]}]}"#.utf8)
        let failed = try DeviceBattery.parse(invalid)
        #expect(failed.devices.isEmpty && failed.incomplete)
        #expect(throws: (any Error).self) { try DeviceBattery.parse(Data("{}".utf8)) }
    }

    @Test func overlappingBatteryViewsShareOneReadAndCancelItWhenTheLastLeaves() async throws {
        let panel = PanelState(announce: { _ in })
        let started = Mutex(0), cancelled = Mutex(0)
        let devices = DevicesModel(panel: panel, isSimulated: false) {
            let attempt = started.withLock { $0 += 1; return $0 }
            if attempt < 3 {
                do { try await Task.sleep(for: .seconds(10)) } catch { cancelled.withLock { $0 += 1 } }
            }
            return DeviceReport(devices: [], incomplete: attempt < 3)
        }
        panel.setVisible(true)
        devices.startWatching()
        defer { devices.stop() }
        try await waitFor { started.withLock { $0 } == 1 }
        devices.startWatching()
        devices.endWatching()
        #expect(started.withLock { $0 } == 1)
        #expect(cancelled.withLock { $0 } == 0)
        devices.endWatching()
        try await waitFor { cancelled.withLock { $0 } == 1 }
        devices.startWatching()
        try await waitFor { started.withLock { $0 } == 2 }
        #expect(devices.report == nil)
        panel.setOccluded(true)
        try await waitFor { cancelled.withLock { $0 } == 2 }
        panel.setOccluded(false)
        try await waitFor { devices.report?.incomplete == false }
        #expect(started.withLock { $0 } == 3)
        devices.endWatching()
    }

    @Test func quittingCancelsBatterySamplingEvenWithVisibleViews() async throws {
        let panel = PanelState(announce: { _ in })
        let started = Mutex(false), cancelled = Mutex(false)
        let devices = DevicesModel(panel: panel, isSimulated: false) {
            started.withLock { $0 = true }
            do { try await Task.sleep(for: .seconds(10)) } catch { cancelled.withLock { $0 = true } }
            return DeviceReport(devices: [])
        }
        panel.setVisible(true)
        devices.startWatching()
        try await waitFor { started.withLock { $0 } }
        devices.stop()
        try await waitFor { cancelled.withLock { $0 } }
        #expect(devices.report == nil)
    }

    @Test func batterySamplesOnlyWhileVisibleAtMostOnceAMinuteAndNeverInSimulation() async {
        let reads = Mutex(0)
        let panel = PanelState(announce: { _ in })
        let read: @Sendable () async -> DeviceReport = {
            reads.withLock { $0 += 1 }
            return DeviceReport(devices: [])
        }
        let devices = DevicesModel(panel: panel, isSimulated: false, read: read)
        let simulated = DevicesModel(panel: panel, isSimulated: true, read: read)
        let now = ContinuousClock.now
        await devices.refresh(now: now)
        #expect(reads.withLock { $0 } == 0)
        panel.setVisible(true)
        await simulated.refresh(now: now)
        #expect(reads.withLock { $0 } == 0)
        await devices.refresh(now: now)
        panel.setVisible(false)
        panel.setVisible(true)
        await devices.refresh(now: now + .seconds(59))
        #expect(reads.withLock { $0 } == 1)
        panel.setOccluded(true)
        await devices.refresh(now: now + .seconds(60))
        #expect(reads.withLock { $0 } == 1)
        panel.setOccluded(false)
        await devices.refresh(now: now + .seconds(60))
        #expect(reads.withLock { $0 } == 2)
    }
}
