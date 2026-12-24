import Darwin
import Foundation
import SystemConfiguration

/// The interface macOS routes traffic through by default, and its address.
nonisolated struct NetworkInterface: Equatable, Sendable {
    var bsdName: String
    var displayName: String
    var address: String?
    let isWiFi: Bool

    init(bsdName: String, displayName: String, address: String?, isWiFi: Bool = false) {
        self.bsdName = bsdName
        self.displayName = displayName
        self.address = address
        self.isWiFi = isWiFi
    }
}

/// Download and upload rates from the 64-bit byte counters of the routing sysctl
/// (`NET_RT_IFLIST2`). Only physical interfaces count: tunnels (VPN `utun`, `ipsec`) carry
/// traffic that also crosses a physical interface, so adding them would count it twice.
nonisolated final class NetworkSampler {
    private var previous: (counters: [UInt16: Counters], time: ContinuousClock.Instant)?
    private var routeBuffer: [UInt8] = []
    private let store = SCDynamicStoreCreate(nil, "Toolsy" as CFString, nil, nil)
    private var interfaceNames = InterfaceNames()

    nonisolated(unsafe) private static let globalIPv4Key: CFString = "State:/Network/Global/IPv4" as CFString
    nonisolated(unsafe) private static let globalIPv6Key: CFString = "State:/Network/Global/IPv6" as CFString

    struct Counters: Equatable, Sendable {
        var received: UInt64
        var sent: UInt64
    }

    func reset() {
        previous = nil
    }

    /// Bytes per second since the previous call; nil for the first call (the baseline).
    func sample() -> (download: Double, upload: Double)? {
        guard let counters = readCountersByIndex() else { return nil }
        let now = ContinuousClock.now
        defer { previous = (counters, now) }
        guard let previous else { return nil }
        let elapsed = (now - previous.time) / .seconds(1)
        guard elapsed > 0 else { return nil }
        var received: UInt64 = 0, sent: UInt64 = 0
        // Interfaces that appeared, vanished or were reset since the last sample add nothing.
        for (index, current) in counters {
            guard let old = previous.counters[index] else { continue }
            received += current.received >= old.received ? current.received - old.received : 0
            sent += current.sent >= old.sent ? current.sent - old.sent : 0
        }
        return (Double(received) / elapsed, Double(sent) / elapsed)
    }

    private static let etherType: UInt8 = 0x06      // IFT_ETHER, also Wi-Fi
    private static let cellularType: UInt8 = 0xFF   // IFT_CELLULAR

    private func readCountersByIndex() -> [UInt16: Counters]? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        if routeBuffer.isEmpty {
            var needed = 0
            guard sysctl(&mib, UInt32(mib.count), nil, &needed, nil, 0) == 0 else { return nil }
            // Interfaces can appear between the two calls; leave room for a few more.
            routeBuffer = [UInt8](repeating: 0, count: needed + 4 * MemoryLayout<if_msghdr2>.size)
        }
        for _ in 0..<3 {
            var length = routeBuffer.count
            let result = routeBuffer.withUnsafeMutableBytes { raw in
                sysctl(&mib, UInt32(mib.count), raw.baseAddress, &length, nil, 0)
            }
            if result == 0 {
                return Self.parseCountersByIndex(from: routeBuffer, length: length)
            }
            guard errno == ENOMEM else { return nil }
            var needed = 0
            guard sysctl(&mib, UInt32(mib.count), nil, &needed, nil, 0) == 0 else { return nil }
            routeBuffer = [UInt8](repeating: 0, count: max(needed + 4 * MemoryLayout<if_msghdr2>.size, routeBuffer.count * 2))
        }
        return nil
    }

    private static func parseCountersByIndex(from buffer: [UInt8], length: Int) -> [UInt16: Counters] {
        var counters: [UInt16: Counters] = [:]
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= length {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                guard header.ifm_msglen > 0 else { break }
                defer { offset += Int(header.ifm_msglen) }
                guard Int32(header.ifm_type) == RTM_IFINFO2,
                      offset + MemoryLayout<if_msghdr2>.size <= length else { continue }
                let message = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                let data = message.ifm_data
                let isUp = message.ifm_flags & IFF_UP != 0 && message.ifm_flags & IFF_LOOPBACK == 0
                guard isUp, data.ifi_type == etherType || data.ifi_type == cellularType else { continue }
                counters[message.ifm_index] = Counters(received: data.ifi_ibytes, sent: data.ifi_obytes)
            }
        }
        return counters
    }

    static func readCounters() -> [String: Counters]? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &length, nil, 0) == 0 else { return nil }
        // Interfaces can appear between the two calls; leave room for a few more.
        length += 4 * MemoryLayout<if_msghdr2>.size
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0 else { return nil }

        let byIndex = parseCountersByIndex(from: buffer, length: length)
        var counters: [String: Counters] = [:]
        counters.reserveCapacity(byIndex.count)
        for (index, value) in byIndex {
            guard let name = interfaceName(Int32(index)) else { continue }
            counters[name] = value
        }
        return counters
    }

    private static func interfaceName(_ index: Int32) -> String? {
        withUnsafeTemporaryAllocation(of: CChar.self, capacity: Int(IF_NAMESIZE)) { name in
            guard let base = name.baseAddress, if_indextoname(UInt32(index), base) != nil else { return nil }
            return String(cString: base)
        }
    }

    // MARK: Primary interface

    /// The primary interface from the system configuration store, with its localized name
    /// ("Wi-Fi") and IPv4 address (or a global IPv6 address if it has no IPv4).
    func primaryInterface() -> NetworkInterface? {
        guard let store else { return nil }
        guard let bsdName = Self.primaryInterfaceName(
            ipv4: SCDynamicStoreCopyValue(store, Self.globalIPv4Key),
            ipv6: SCDynamicStoreCopyValue(store, Self.globalIPv6Key)
        ) else { return nil }
        let info = interfaceNames.info(of: bsdName)
        return NetworkInterface(bsdName: bsdName, displayName: info.displayName,
                                address: Self.address(of: bsdName), isWiFi: info.isWiFi)
    }

    /// The primary interface named by the store's global IPv4 entry, or by its IPv6 entry on a network
    /// that gives the Mac no IPv4. Short-circuits IPv6 lookup when IPv4 already names one.
    static func primaryInterfaceName(ipv4: Any?, ipv6: @autoclosure () -> Any?) -> String? {
        if let name = (ipv4 as? [String: Any])?["PrimaryInterface"] as? String { return name }
        if let name = (ipv6() as? [String: Any])?["PrimaryInterface"] as? String { return name }
        return nil
    }

    private static func address(of interface: String) -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        return interface.withCString { target in
            withUnsafeTemporaryAllocation(of: CChar.self, capacity: Int(NI_MAXHOST)) { host in
                guard let hostBase = host.baseAddress else { return nil }
                var ipv6: String?
                for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
                    guard let address = entry.pointee.ifa_addr else { continue }
                    let family = Int32(address.pointee.sa_family)
                    guard family == AF_INET || (family == AF_INET6 && ipv6 == nil) else { continue }
                    guard let name = entry.pointee.ifa_name, strcmp(name, target) == 0 else { continue }
                    if family == AF_INET6 {
                        let isLinkLocal = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { sin6 in
                            let bytes = sin6.pointee.sin6_addr.__u6_addr.__u6_addr8
                            return bytes.0 == 0xfe && (bytes.1 & 0xc0) == 0x80
                        }
                        if isLinkLocal { continue }
                    }
                    guard getnameinfo(address, socklen_t(address.pointee.sa_len), hostBase, socklen_t(host.count),
                                      nil, 0, NI_NUMERICHOST) == 0 else { continue }
                    let text = String(cString: hostBase)
                    if family == AF_INET { return text }
                    ipv6 = text
                }
                return ipv6
            }
        }
    }
}

/// The localized names of the network interfaces ("Wi-Fi", "USB 10/100/1000 LAN") by BSD name. They are read
/// once, and again when an interface is asked for that they lack, such as an adapter plugged in since.
nonisolated struct InterfaceNames: Sendable {
    struct Info: Equatable, Sendable {
        var displayName: String
        var isWiFi: Bool
    }

    private var interfaces: [String: Info]?
    private let read: @Sendable () -> [String: Info]

    /// Uses `SCNetworkInterfaceCopyAll` off the main actor.
    init() {
        self.read = InterfaceNames.readInterfaceInfo
    }

    /// Custom reader for `@MainActor` test doubles.
    @MainActor
    init(read: @escaping @MainActor () -> [String: String]) {
        self.read = {
            MainActor.assumeIsolated {
                read().mapValues { Info(displayName: $0, isWiFi: false) }
            }
        }
    }

    /// The localized name and Wi-Fi flag of `bsdName`; "VPN" for a tunnel, which has none; else the BSD name itself.
    mutating func info(of bsdName: String) -> Info {
        let isTunnel = ["utun", "ipsec", "ppp"].contains { bsdName.hasPrefix($0) }
        if interfaces == nil || (interfaces?[bsdName] == nil && !isTunnel) {
            interfaces = read()
        }
        return interfaces?[bsdName] ?? Info(displayName: isTunnel ? "VPN" : bsdName, isWiFi: false)
    }

    /// The localized name of `bsdName`; "VPN" for a tunnel, which has none; else the BSD name itself.
    mutating func displayName(of bsdName: String) -> String {
        info(of: bsdName).displayName
    }

    static func readInterfaceInfo() -> [String: Info] {
        let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        return Dictionary(interfaces.compactMap { interface in
            guard let bsd = SCNetworkInterfaceGetBSDName(interface) as String?,
                  let name = SCNetworkInterfaceGetLocalizedDisplayName(interface) as String? else { return nil }
            let isWiFi = (SCNetworkInterfaceGetInterfaceType(interface) as String?) == (kSCNetworkInterfaceTypeIEEE80211 as String)
            return (bsd, Info(displayName: name, isWiFi: isWiFi))
        }, uniquingKeysWith: { first, _ in first })
    }

    static func readLocalizedNames() -> [String: String] {
        readInterfaceInfo().mapValues(\.displayName)
    }
}
