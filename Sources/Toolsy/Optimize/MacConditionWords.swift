import SwiftUI

/// The condition in words: a headline, and one plain sentence with the facts behind it.
extension MacCondition {
    var headline: String {
        switch self {
        case .smooth: String(localized: "Everything runs smoothly")
        case .busy: String(localized: "The processor is fully used")
        case .overloaded: String(localized: "The processor is overloaded")
        case .hot: String(localized: "The Mac is hot, macOS slows it down")
        case .memoryShort: String(localized: "Memory is short")
        case .diskNearlyFull: String(localized: "The startup disk is nearly full")
        }
    }

    var sentence: String {
        switch self {
        case .smooth(let free?):
            String(localized: "The processor keeps up, there is enough memory, and \(Format.storage(free)) are free on the disk.")
        case .smooth(nil):
            String(localized: "The processor keeps up, and there is enough memory.")
        case .busy:
            String(localized: "All cores are at work, but nothing has to wait for long.")
        case .overloaded(let times):
            String(localized: "There is \(Format.tenths(times)) times as much work as the cores can do.")
        case .hot:
            String(localized: "Everything takes longer until it has cooled down.")
        case .memoryShort(let swapped?):
            String(localized: "\(Format.memory(swapped)) had to move to the disk, which is far slower than memory.")
        case .memoryShort(nil):
            String(localized: "Apps ask for more than macOS has left to give.")
        case .diskNearlyFull(let disk) where disk.available < MacAlert.lowFreeSpace:
            String(localized: "\(Format.storage(disk.available)) of \(Format.storage(disk.total)) are free. Apps may fail to save their work.")
        case .diskNearlyFull(let disk):
            String(localized: "\(Format.storage(disk.available)) of \(Format.storage(disk.total)) are free, and macOS needs some of that itself.")
        }
    }

    /// How much work waits for each core. From ten on without the decimal: under a ring there is little room.
    static func queue(_ waiting: Double) -> String {
        guard waiting > 0 else { return String(localized: "Nothing waiting") }
        let number = waiting < 10 ? Format.tenths(waiting) : waiting.rounded().formatted()
        return String(localized: "\(number) waiting per core")
    }

    var symbol: String {
        switch self {
        case .smooth: "checkmark"
        case .busy, .overloaded: "cpu.fill"
        case .hot: "thermometer.high"
        case .memoryShort: "memorychip.fill"
        case .diskNearlyFull: "internaldrive.fill"
        }
    }

    var tint: Color {
        switch self {
        case .smooth: .green
        case .busy: .blue
        case .overloaded, .memoryShort: .orange
        case .hot: .red
        case .diskNearlyFull(let disk): disk.available < MacAlert.lowFreeSpace ? .red : .orange
        }
    }
}
