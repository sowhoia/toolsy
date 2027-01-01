import SwiftUI

extension DeviceBattery.Level {
    @MainActor var label: String? {
        switch id {
        case .main: nil
        case .left: String(localized: "Left")
        case .right: String(localized: "Right")
        case .chargingCase: String(localized: "Case")
        }
    }

    @MainActor var text: String { Format.percent(Double(percent) / 100) }

    @MainActor var tint: Color {
        percent <= 10 ? .red : percent <= 20 ? .orange : .ink
    }
}

struct DeviceObserver: View {
    @Environment(DevicesModel.self) private var model

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onAppear { model.startWatching() }
            .onDisappear { model.endWatching() }
    }
}

struct DeviceList: View {
    @Environment(DevicesModel.self) private var model

    var body: some View {
        Tile(padding: Metrics.gridTilePadding) {
            VStack(alignment: .leading, spacing: 12) {
                NetworkHeading(title: String(localized: "Device batteries"), symbol: "battery.75percent")
                if let report = model.report {
                    if report.incomplete {
                        InlineBanner(String(localized: "Some batteries couldn’t be read. Check Bluetooth and try again in a minute."))
                    } else if report.devices.isEmpty {
                        Text("Connect headphones, a keyboard, a mouse or a trackpad to see the charge.")
                            .font(.rowLabel).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(report.devices) { device in
                        HStack(spacing: 9) {
                            Image(systemName: device.symbol).frame(width: 20).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(device.name).font(.rowLabel.weight(.medium))
                                    Spacer()
                                    if device.levels.count == 1, let level = device.levels.first, level.id == .main {
                                        charge(level)
                                    }
                                }
                                if device.levels.count > 1 || device.levels.first?.id != .main {
                                    HStack(spacing: 12) {
                                        ForEach(device.levels) { level in
                                            VStack(alignment: .leading, spacing: 3) {
                                                HStack(spacing: 4) {
                                                    if let label = level.label {
                                                        Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
                                                    }
                                                    charge(level)
                                                }
                                                LevelBar(fraction: Double(level.percent) / 100, tint: level.tint, height: 4)
                                            }
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                    }
                                }
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                } else {
                    PlaceholderRow(index: 0)
                }
            }
        }
        .debugAnchor("network-devices")
    }

    private func charge(_ level: DeviceBattery.Level) -> some View {
        Text(level.text).font(.rowValue.weight(.semibold)).foregroundStyle(level.tint).lineLimit(1)
    }
}
