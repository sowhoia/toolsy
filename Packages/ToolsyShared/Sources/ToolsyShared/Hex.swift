import Foundation

/// Lowercase hexadecimal encoding for contiguous byte sequences.
public enum Hex {
    private static let digits: (
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
    ) = (
        0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37,
        0x38, 0x39, 0x61, 0x62, 0x63, 0x64, 0x65, 0x66
    )

    /// Encodes `bytes` as two lowercase ASCII hex digits per byte.
    public static func encode(_ bytes: some ContiguousBytes) -> String {
        bytes.withUnsafeBytes { raw in
            String(unsafeUninitializedCapacity: raw.count * 2) { buffer in
                withUnsafeBytes(of: digits) { table in
                    var index = 0
                    for byte in raw {
                        buffer[index] = table[Int(byte >> 4)]
                        buffer[index + 1] = table[Int(byte & 0x0F)]
                        index += 2
                    }
                    return index
                }
            }
        }
    }
}
