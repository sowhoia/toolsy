import Darwin
import Foundation
import Testing
@testable import Toolsy

struct ConnectionCarrierTests {
    @Test func theSettingsNameProxiesOnThisMac() {
        #expect(ConnectionCarrier.proxyPorts(in: [:]).isEmpty)
        #expect(ConnectionCarrier.proxyPorts(in: [
            "HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": 7890,
            "HTTPSEnable": 1, "HTTPSProxy": "localhost", "HTTPSPort": 7891,
            "SOCKSEnable": 1, "SOCKSProxy": "::1", "SOCKSPort": 7892,
        ]) == [7890, 7891, 7892])
    }

    @Test func whatIsSwitchedOffOrElsewhereDoesNotCount() {
        #expect(ConnectionCarrier.proxyPorts(in: [
            "HTTPEnable": 0, "HTTPProxy": "127.0.0.1", "HTTPPort": 7890,
            "HTTPSEnable": 1, "HTTPSProxy": "proxy.example.com", "HTTPSPort": 8080,
            "SOCKSEnable": 1, "SOCKSProxy": "127.0.0.1",
            "ProxyAutoConfigEnable": 1, "ProxyAutoConfigURLString": "https://example.com:8443/proxy.pac",
        ]).isEmpty)
    }

    @Test func aFileOfRulesServedOnThisMacTellsThePortToo() {
        #expect(ConnectionCarrier.proxyPorts(in: ["ProxyAutoConfigEnable": 1,
                                                  "ProxyAutoConfigURLString": "http://127.0.0.1:33331/commands/pac"]) == [33331])
        #expect(ConnectionCarrier.proxyPorts(in: ["ProxyAutoConfigEnable": 0,
                                                  "ProxyAutoConfigURLString": "http://127.0.0.1:33331/commands/pac"]).isEmpty)
    }

    /// A socket of the test's own, which only this Mac can reach.
    @Test func aProcessListensOnlyOnceItAcceptsConnections() throws {
        let file = socket(AF_INET, SOCK_STREAM, 0)
        try #require(file >= 0)
        defer { close(file) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        try withUnsafeMutablePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                try #require(bind(file, address, length) == 0)
                try #require(getsockname(file, address, &length) == 0)
            }
        }
        let port = Int(UInt16(bigEndian: address.sin_port))
        let member = ProcessMember(key: ProcessKey(pid: getpid(), start: 1), executable: "/usr/local/bin/proxy", parent: 1,
                                   started: nil, memory: nil, cpu: 0, power: nil)
        #expect(!ConnectionCarrier.listens(getpid(), on: [port]))
        try #require(listen(file, 1) == 0)
        #expect(ConnectionCarrier.listens(getpid(), on: [port]))
        #expect(!ConnectionCarrier.listens(getpid(), on: []))
        #expect(ConnectionCarrier.isAmong([member], proxyPorts: [port]))
        #expect(!ConnectionCarrier.isAmong([member], proxyPorts: []))
        #expect(!ConnectionCarrier.listens(1, on: [port]), "another user's process cannot be read, and is out of reach anyway")

        let proxy = ProcessGroup(id: "proxy", name: "proxy", icon: nil, memory: nil, cpu: 0, processCount: 1, canQuit: false,
                                 applicationPID: nil, role: .program, members: [member])
        func carries(_ wanted: Double) -> Bool {
            let demands = [member.key: ProcessDemand(cpu: 0.1, threads: wanted, yields: false)]
            return OverloadPolicy.Program(proxy, demands: demands, use: [], lastUse: nil, proxyPorts: [port]).carriesConnections
        }
        #expect(carries(1))
        #expect(!carries(0.9), "too light to be slowed down, so it is not worth looking")
    }

    @Test func aTunnelIsKnownByWhatItsExtensionIsFor() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ToolsyTunnel-\(UUID().uuidString)",
                                                                      directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }  // best effort: a temporary folder
        func executable(_ name: String, extensionPoint: String) throws -> String {
            let contents = folder.appending(path: "VPN.app/Contents/PlugIns/\(name).appex/Contents", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            let info: [String: Any] = ["CFBundleIdentifier": "test.\(name)",
                                       "NSExtension": ["NSExtensionPointIdentifier": extensionPoint]]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: contents.appending(path: "Info.plist"))
            return contents.appending(path: "MacOS/\(name)").path(percentEncoded: false)
        }
        let tunnel = try executable("tunnel", extensionPoint: "com.apple.networkextension.packet-tunnel")
        #expect(ConnectionCarrier.isTunnel(tunnel))
        let member = ProcessMember(key: ProcessKey(pid: 1, start: 1), executable: tunnel, parent: 1, started: nil, memory: nil, cpu: 0,
                                   power: nil)
        #expect(ConnectionCarrier.isAmong([member], proxyPorts: []))
        #expect(!ConnectionCarrier.isTunnel(try executable("widget", extensionPoint: "com.apple.widgetkit-extension")))
        #expect(!ConnectionCarrier.isTunnel("/Applications/VPN.app/Contents/MacOS/VPN"))
        #expect(!ConnectionCarrier.isTunnel("/nowhere/Gone.appex/Contents/MacOS/Gone"))
    }
}
