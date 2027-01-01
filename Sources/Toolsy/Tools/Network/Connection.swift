import Foundation
import SystemConfiguration

/// The default route, the addresses assigned to its interface, and the system's default resolvers. No name resolution
/// or access to the name of the wireless network is needed.
nonisolated struct Connection: Equatable, Sendable {
    let interface: NetworkInterface
    let ipv4: String?
    let ipv6: String?
    let router: String?
    let dns: [String]

    static func read(names: inout InterfaceNames, snapshot: [String: [String: Any]]?) throws -> Self? {
        guard let snapshot else { throw CocoaError(.fileReadUnknown) }
        func value(_ key: String) -> [String: Any]? { snapshot["State:/Network/" + key] }
        let v4 = value("Global/IPv4"), v6 = value("Global/IPv6")
        guard let name = NetworkSampler.primaryInterfaceName(ipv4: v4, ipv6: v6) else { return nil }
        let info = names.info(of: name)
        let addresses = value("Interface/\(name)/IPv6")?["Addresses"] as? [String] ?? []
        let ipv4 = (value("Interface/\(name)/IPv4")?["Addresses"] as? [String])?.first
        let ipv6 = addresses.first { !$0.lowercased().hasPrefix("fe80:") } ?? addresses.first
        let router = [v4, v6].compactMap { global in
            global?["PrimaryInterface"] as? String == name ? global?["Router"] as? String : nil
        }.first
        let dns = value("Global/DNS")?["ServerAddresses"] as? [String] ?? []
        return Self(interface: NetworkInterface(bsdName: name, displayName: info.displayName, address: ipv4 ?? ipv6,
                                                isWiFi: info.isWiFi),
                    ipv4: ipv4, ipv6: ipv6, router: router, dns: dns)
    }
}

actor ConnectionReader {
    private var names = InterfaceNames()

    func read() throws -> Connection? {
        guard let store = SCDynamicStoreCreate(nil, "Toolsy" as CFString, nil, nil) else { throw CocoaError(.fileReadUnknown) }
        // Missing routes mean offline. Copying the keys together distinguishes that from a failed read.
        let keys = ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6", "State:/Network/Global/DNS"]
        let patterns = ["^State:/Network/Interface/[^/]+/IPv[46]$"]
        let snapshot = SCDynamicStoreCopyMultiple(store, keys as CFArray, patterns as CFArray) as? [String: [String: Any]]
        return try Connection.read(names: &names, snapshot: snapshot)
    }
}
