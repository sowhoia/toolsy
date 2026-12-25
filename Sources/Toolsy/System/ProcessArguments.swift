import Darwin
import Foundation

/// The arguments a process was started with, as the kernel keeps them. They can hold passwords and tokens, and the process's
/// environment lies right behind them. So they are read for one purpose, naming a program after the script it runs
/// (`ProgramNaming`), are never kept, logged or shown, and the memory they were read into is cleared.
nonisolated enum ProcessArguments {
    /// More than enough to reach the script on any command line; what follows it belongs to the script.
    private static let mostArguments = 256

    /// The arguments of a process of the user, the first being its own name for itself. Empty when they cannot be read.
    static func read(of pid: pid_t) -> [String] {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var needed = 0
        guard sysctl(&mib, u_int(mib.count), nil, &needed, nil, 0) == 0, needed > 0 else { return [] }
        // A buffer that is too small gets the end of the area, which is the environment. One byte to spare tells when that
        // happened, should the process have started another program since it was asked for the size.
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: needed + 1, alignment: MemoryLayout<Int32>.alignment)
        defer {
            memset_s(buffer.baseAddress, buffer.count, 0, buffer.count)
            buffer.deallocate()
        }
        var size = buffer.count
        guard sysctl(&mib, u_int(mib.count), buffer.baseAddress, &size, nil, 0) == 0, size < buffer.count else { return [] }
        return parse(UnsafeRawBufferPointer(rebasing: buffer[..<size]))
    }

    /// The arguments in what the kernel returns: their number, the path of the executable, zeros up to a multiple of 8 counted
    /// from the path, the arguments one after the other, then the environment.
    ///
    /// Arguments can be empty: a program that writes a title over them, or wipes them, leaves zeros. Taking them to begin at
    /// the first byte that is not zero would then read the environment, so they begin at their exact place, and a buffer that
    /// is laid out in any other way has none.
    static func parse(_ buffer: UnsafeRawBufferPointer) -> [String] {
        let path = MemoryLayout<Int32>.size
        guard buffer.count > path else { return [] }
        let count = min(Int(buffer.loadUnaligned(as: Int32.self)), mostArguments)
        guard count > 0, let pathEnd = buffer[path...].firstIndex(of: 0) else { return [] }
        let start = path + (pathEnd - path + 8) / 8 * 8
        guard start <= buffer.count, buffer[pathEnd..<start].allSatisfy({ $0 == 0 }) else { return [] }
        var arguments: [String] = []
        var index = start
        // An argument without its closing zero is cut off, and half a name is worse than none.
        while arguments.count < count, let end = buffer[index...].firstIndex(of: 0) {
            arguments.append(String(decoding: buffer[index..<end], as: UTF8.self))
            index = end + 1
        }
        return arguments
    }
}
