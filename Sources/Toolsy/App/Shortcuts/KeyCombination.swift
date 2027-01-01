import AppKit
import Carbon.HIToolbox

/// Only physical keys and modifiers go on disk. The printed letter belongs to today's input source.
struct KeyCombination: Hashable, Codable {
    let code: UInt16
    private let modifiers: UInt

    private static let mask: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
    private static let functions: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]
    private static let special: [UInt16: (String, String)] = [
        36: ("↩", "\r"), 48: ("⇥", "\t"), 49: (String(localized: "Space"), " "), 76: ("⌤", "\u{3}"),
        115: ("↖", "\u{f729}"), 119: ("↘", "\u{f72b}"), 116: ("⇞", "\u{f72c}"), 121: ("⇟", "\u{f72d}"),
        123: ("←", "\u{f702}"), 124: ("→", "\u{f703}"), 125: ("↓", "\u{f701}"), 126: ("↑", "\u{f700}")
    ]

    init(code: UInt16, flags: NSEvent.ModifierFlags) {
        self.code = code
        modifiers = flags.intersection(Self.mask).rawValue
    }

    var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }

    var isValid: Bool {
        guard code < 128, ![51, 53, 117].contains(code), !(54...63).contains(code),
              flags.isSubset(of: Self.mask) else { return false }
        return !flags.intersection([.command, .control, .option]).isEmpty || Self.functions.contains(code)
    }

    var caps: [String] {
        var result: [String] = []
        if flags.contains(.control) { result.append("⌃") }
        if flags.contains(.option) { result.append("⌥") }
        if flags.contains(.shift) { result.append("⇧") }
        if flags.contains(.command) { result.append("⌘") }
        if let index = Self.functions.firstIndex(of: code) { result.append("F\(index + 1)") }
        else { result.append(Self.special[code]?.0 ?? character.uppercased()) }
        return result
    }

    var equivalent: String {
        if let index = Self.functions.firstIndex(of: code), let scalar = Unicode.Scalar(0xf704 + index) {
            return String(scalar)
        }
        return Self.special[code]?.1 ?? character.lowercased()
    }

    private var character: String {
        #if !DEBUG
        if let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
           let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) {
            let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue()
            var dead: UInt32 = 0, count = 0
            var buffer = [UniChar](repeating: 0, count: 8)
            let status = UCKeyTranslate(UnsafeRawPointer(CFDataGetBytePtr(data)).assumingMemoryBound(to: UCKeyboardLayout.self),
                                        code, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                        OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, buffer.count, &count, &buffer)
            if status == noErr, count > 0 { return String(decoding: buffer.prefix(count), as: UTF16.self) }
        }
        #endif
        // The stand has an ANSI keyboard and never queries the user's input sources.
        let letters = Array("asdfhgzxcv§bqweryt123465=97-80]ou[ip lj'k;\\,/nm.  \u{60}")
        return Int(code) < letters.count ? String(letters[Int(code)]) : "#\(code)"
    }
}

extension HotKeyAction {
    var suggested: KeyCombination {
        let code: UInt16 = switch self {
        case .openPanel: 17 // T
        case .search: 40 // K
        case .clipboard: 9 // V
        case .pasteNext: 11 // B
        case .shelf: 1 // S
        case .note: 45 // N
        case .screenshot: 35 // P
        case .screenText: 7 // X
        case .colour: 8 // C
        case .darkMode: 2 // D
        case .microphone: 46 // M
        case .lock: 37 // L
        }
        let short = self == .clipboard || self == .pasteNext
        return KeyCombination(code: code, flags: short ? [.control, .option] : [.control, .option, .command])
    }
}
