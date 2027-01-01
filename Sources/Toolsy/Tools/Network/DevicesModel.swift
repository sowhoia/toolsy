import Foundation
import IOKit
import Observation
import ToolsyShared

nonisolated struct DeviceBattery: Identifiable, Equatable, Sendable {
    nonisolated enum Part: String, Sendable { case main, left, right, chargingCase }

    nonisolated struct Level: Identifiable, Equatable, Sendable {
        let id: Part
        let percent: Int
    }

    let id: String
    let name: String
    let symbol: String
    let levels: [Level]

    var lowest: Int { levels.map(\.percent).min() ?? 0 }

    init?(name: String, address: String? = nil, type: String = "", levels: [Level]) {
        guard !name.isEmpty, !levels.isEmpty, levels.allSatisfy({ (0...100).contains($0.percent) }) else { return nil }
        let identity = address?.filter(\.isHexDigit).lowercased() ?? ""
        id = identity.count == 12 ? identity : name.lowercased()
        self.name = name
        self.levels = levels
        let kind = (type + " " + name).lowercased()
        if kind.contains("keyboard") { symbol = "keyboard" }
        else if kind.contains("trackpad") { symbol = "rectangle.and.hand.point.up.left" }
        else if kind.contains("mouse") { symbol = "computermouse" }
        else if kind.contains("airpods") { symbol = "airpodspro" }
        else if kind.contains("head") || kind.contains("audio") || levels.count > 1 { symbol = "headphones" }
        else { symbol = "battery.75percent" }
    }

    static func parse(_ data: Data) throws -> DeviceReport {
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let sections = json?["SPBluetoothDataType"] as? [[String: Any]] else { throw CocoaError(.fileReadCorruptFile) }
        var devices: [Self] = [], incomplete = false
        for section in sections {
            guard let connected = section["device_connected"] else { continue }
            guard let entries = connected as? [[String: [String: Any]]] else { throw CocoaError(.fileReadCorruptFile) }
            for entry in entries {
                for (name, fields) in entry {
                    func level(_ part: Part, _ key: String) -> Level? {
                        guard let value = fields["device_batteryLevel" + key] else { return nil }
                        let number = String(describing: value).trimmingCharacters(in: .whitespacesAndNewlines.union(["%"]))
                        guard let percent = Int(number), (0...100).contains(percent) else {
                            incomplete = true
                            return nil
                        }
                        return Level(id: part, percent: percent)
                    }
                    var parts = [level(.left, "Left"), level(.right, "Right"), level(.chargingCase, "Case")].compactMap { $0 }
                    if !parts.contains(where: { $0.id == .left || $0.id == .right }), let main = level(.main, "Main") {
                        parts.insert(main, at: 0)
                    }
                    if let device = Self(name: name, address: fields["device_address"] as? String,
                                         type: fields["device_minorType"] as? String ?? "", levels: parts) {
                        devices.append(device)
                    }
                }
            }
        }
        return DeviceReport(devices: devices, incomplete: incomplete)
    }

    static func merge(_ bluetooth: [Self], _ hid: [Self]) -> [Self] {
        var devices: [String: Self] = [:]
        for device in bluetooth { devices[device.id] = device }
        for device in hid {
            // Some keyboards report the hardware address in only one of the two places.
            guard devices[device.id] == nil, !bluetooth.contains(where: {
                $0.name == device.name && ($0.id == $0.name.lowercased() || device.id == device.name.lowercased())
            }) else { continue }
            devices[device.id] = device
        }
        return devices.values.sorted { ($0.lowest, $0.name, $0.id) < ($1.lowest, $1.name, $1.id) }
    }

    private static func peripherals() throws -> [Self] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleDeviceManagementHIDEventService"),
                                           &iterator) == KERN_SUCCESS else { throw CocoaError(.fileReadUnknown) }
        defer { IOObjectRelease(iterator) }
        var devices: [Self] = []
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            guard let name = IOKitHelpers.stringProperty(entry, "Product" as CFString),
                  let value = IOKitHelpers.int64Property(entry, "BatteryPercent" as CFString), (0...100).contains(value),
                  let device = Self(name: name, address: IOKitHelpers.stringProperty(entry, "SerialNumber" as CFString),
                                    levels: [Level(id: .main, percent: Int(value))]) else { continue }
            devices.append(device)
        }
        return devices
    }

    @concurrent static func read() async -> DeviceReport {
        var bluetooth: [Self] = [], hid: [Self] = [], incomplete = false
        do {
            let result = try await ProcessRunner.run(.init(executable: URL(filePath: "/usr/sbin/system_profiler"),
                                                           arguments: ["SPBluetoothDataType", "-json"], timeout: 12))
            guard result.succeeded else { throw CocoaError(.fileReadUnknown) }
            let report = try parse(result.stdout)
            bluetooth = report.devices
            incomplete = report.incomplete
        } catch {
            incomplete = true
        }
        guard !Task.isCancelled else { return DeviceReport(devices: [], incomplete: true) }
        do {
            hid = try peripherals()
        } catch {
            incomplete = true
        }
        return DeviceReport(devices: merge(bluetooth, hid), incomplete: incomplete)
    }
}

nonisolated struct DeviceReport: Equatable, Sendable {
    let devices: [DeviceBattery]
    var incomplete = false
}

/// A tile and a page can overlap as one takes the other's place. They share both the current read and its deadline.
@Observable
final class DevicesModel {
    private(set) var report: DeviceReport?
    @ObservationIgnored private var canSample = false
    @ObservationIgnored private let read: @Sendable () async -> DeviceReport
    @ObservationIgnored private var next: ContinuousClock.Instant?
    @ObservationIgnored private var watchers = 0
    @ObservationIgnored private var sampling: Task<Void, Never>?

    init(panel: PanelState, isSimulated: Bool, read: @escaping @Sendable () async -> DeviceReport = DeviceBattery.read) {
        self.read = read
        if isSimulated {
            report = Self.example
        } else {
            panel.addSamplingHandler { [weak self] visible in
                self?.canSample = visible
                self?.updateSampling()
            }
        }
    }

    func startWatching() {
        watchers += 1
        updateSampling()
    }

    func endWatching() {
        watchers -= 1
        updateSampling()
    }

    private func updateSampling() {
        guard canSample, watchers > 0 else {
            sampling?.cancel()
            sampling = nil
            return
        }
        guard sampling == nil else { return }
        sampling = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                guard let next = self?.next else { return }
                do { try await Task.sleep(until: next, clock: .continuous) } catch { return }
            }
        }
    }

    func stop() {
        canSample = false
        updateSampling()
    }

    func refresh(now: ContinuousClock.Instant = .now) async {
        guard canSample, !Task.isCancelled, next.map({ now >= $0 }) ?? true else { return }
        let sample = await read()
        guard !Task.isCancelled else { return }
        report = sample
        next = now + .seconds(60)
    }

    private static var example: DeviceReport {
        let devices = [
            DeviceBattery(name: "AirPods Pro", levels: [.init(id: .left, percent: 84), .init(id: .right, percent: 79),
                                                        .init(id: .chargingCase, percent: 18)]),
            DeviceBattery(name: "Magic Keyboard", levels: [.init(id: .main, percent: 92)]),
            DeviceBattery(name: "Magic Trackpad", levels: [.init(id: .main, percent: 61)]),
            DeviceBattery(name: "Magic Mouse", levels: [.init(id: .main, percent: 46)])
        ].compactMap { $0 }
        return DeviceReport(devices: DeviceBattery.merge(devices, []))
    }

    #if DEBUG
    func preview(_ state: String) {
        report = state == "empty" || state == "error" ? DeviceReport(devices: [], incomplete: state == "error") : Self.example
    }
    #endif
}
