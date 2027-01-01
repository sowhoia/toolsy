import CFNetwork
import Darwin
import Foundation

/// Programs that other programs' connections run through: the proxy on this Mac that the system's settings point to, or a
/// VPN app's tunnel. The background state holds back a program's network too, so slowing one of these down would slow down
/// everything the user does online. A VPN that is a system extension runs as root, where Toolsy has no say anyway.
nonisolated enum ConnectionCarrier {
    /// Whether one of `members` is such a program. `proxyPorts` are the system's now. This looks through the files the
    /// processes have open, so it is asked only about a program that is about to be slowed down.
    static func isAmong(_ members: [ProcessMember], proxyPorts: Set<Int>) -> Bool {
        members.contains { member in
            isTunnel(member.executable) || !proxyPorts.isEmpty && listens(member.key.pid, on: proxyPorts)
        }
    }

    // MARK: Proxies

    /// The ports of this Mac that the system's proxy settings point to.
    static func proxyPorts() -> Set<Int> {
        guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] else { return [] }
        return proxyPorts(in: settings)
    }

    /// `settings` as `CFNetworkCopySystemProxySettings` gives them.
    static func proxyPorts(in settings: [String: Any]) -> Set<Int> {
        let kinds = [(kCFNetworkProxiesHTTPEnable, kCFNetworkProxiesHTTPProxy, kCFNetworkProxiesHTTPPort),
                     (kCFNetworkProxiesHTTPSEnable, kCFNetworkProxiesHTTPSProxy, kCFNetworkProxiesHTTPSPort),
                     (kCFNetworkProxiesSOCKSEnable, kCFNetworkProxiesSOCKSProxy, kCFNetworkProxiesSOCKSPort)]
        var ports: Set<Int> = []
        for (enable, host, port) in kinds {
            guard (settings[enable as String] as? NSNumber)?.boolValue == true, let host = settings[host as String] as? String,
                  isThisMac(host), let port = (settings[port as String] as? NSNumber)?.intValue else { continue }
            ports.insert(port)
        }
        // The file with the rules is served by the proxy app itself, which also tells its port.
        if (settings[kCFNetworkProxiesProxyAutoConfigEnable as String] as? NSNumber)?.boolValue == true,
           let address = settings[kCFNetworkProxiesProxyAutoConfigURLString as String] as? String, let url = URL(string: address),
           let host = url.host(percentEncoded: false), isThisMac(host), let port = url.port {
            ports.insert(port)
        }
        return ports
    }

    private static func isThisMac(_ host: String) -> Bool {
        host == "localhost" || host == "::1" || host.hasPrefix("127.")
    }

    /// Whether the process accepts connections on one of `ports`.
    static func listens(_ pid: pid_t, on ports: Set<Int>) -> Bool {
        hasListener(pid) { port, _ in ports.contains(port) }
    }

    static func hasListener(_ pid: pid_t, matching matches: (Int, socket_info) -> Bool) -> Bool {
        let stride = MemoryLayout<proc_fdinfo>.stride
        let expected = Int(proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)) / stride
        guard expected > 0 else { return false }  // exited, or not the user's
        // With room for files opened between the two calls.
        var files = [proc_fdinfo](repeating: proc_fdinfo(), count: expected + 16)
        let bytes = files.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        return files.prefix(max(0, Int(bytes)) / stride).contains { file in
            guard file.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) else { return false }
            return listeningPort(of: file.proc_fd, in: pid).map { matches($0.0, $0.1) } ?? false
        }
    }

    private static func listeningPort(of file: Int32, in pid: pid_t) -> (Int, socket_info)? {
        var info = socket_fdinfo()
        let size = Int32(MemoryLayout<socket_fdinfo>.size)
        guard proc_pidfdinfo(pid, file, PROC_PIDFDSOCKETINFO, &info, size) == size,
              info.psi.soi_kind == SOCKINFO_TCP else { return nil }
        let tcp = info.psi.soi_proto.pri_tcp
        guard tcp.tcpsi_state == TSI_S_LISTEN else { return nil }
        // A 16-bit number in network byte order in an `int`.
        return (Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport))), info.psi)
    }

    // MARK: Tunnels

    /// Whether the executable is an app extension that carries or filters the network: a VPN from the App Store.
    static func isTunnel(_ executable: String) -> Bool {
        guard let end = executable.range(of: ".appex/") else { return false }
        let bundle = Bundle(path: String(executable[..<end.upperBound]))
        let info = bundle?.object(forInfoDictionaryKey: "NSExtension") as? [String: Any]
        return (info?["NSExtensionPointIdentifier"] as? String)?.hasPrefix("com.apple.networkextension.") == true
    }
}
