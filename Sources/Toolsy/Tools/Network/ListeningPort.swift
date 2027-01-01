import AppKit

/// IPv4 and IPv6 sockets belonging to the same process often share a port. It is private to this Mac only when all
/// of them are bound to loopback. A firewall may still block connections to a network binding.
nonisolated struct PortBinding: Identifiable, Equatable, Sendable {
    nonisolated struct ID: Hashable, Sendable {
        let process: ProcessKey
        let number: Int
    }

    let id: ID
    var localOnly: Bool

    static func isLoopback(family: Int32, address: in6_addr) -> Bool {
        withUnsafeBytes(of: address) { bytes in
            if family == AF_INET { return bytes[12] == 127 }
            guard family == AF_INET6, bytes.prefix(10).allSatisfy({ $0 == 0 }) else { return false }
            if bytes[10] == 255 && bytes[11] == 255 { return bytes[12] == 127 }
            return bytes[10..<15].allSatisfy { $0 == 0 } && bytes[15] == 1
        }
    }

    private static func listeners(of key: ProcessKey) -> [Self] {
        var sockets: [Self] = []
        _ = ConnectionCarrier.hasListener(key.pid) { number, socket in
            let address = socket.soi_proto.pri_tcp.tcpsi_ini.insi_laddr.ina_6
            let local = isLoopback(family: socket.soi_family, address: address)
            sockets.append(Self(id: ID(process: key, number: number), localOnly: local))
            return false
        }
        guard !sockets.isEmpty, ProcessSampler.key(of: key.pid) == key else { return [] }
        return sockets
    }

    @concurrent static func read(_ processes: [ProcessKey],
                                 listeners: @Sendable (ProcessKey) -> [Self] = listeners(of:)) async -> [Self] {
        var bindings: [ID: Bool] = [:]
        for key in processes {
            if Task.isCancelled { return [] }
            for socket in listeners(key) {
                bindings[socket.id] = socket.localOnly && bindings[socket.id] != false
            }
        }
        return bindings.map { Self(id: $0.key, localOnly: $0.value) }.sorted {
            ($0.id.number, $0.id.process.pid) < ($1.id.number, $1.id.process.pid)
        }
    }
}

struct ListeningPort: Identifiable {
    let binding: PortBinding
    let group: ProcessGroup
    let member: ProcessMember

    var id: PortBinding.ID { binding.id }
    var number: Int { id.number }
    var address: String { "http://localhost:\(number)" }
    var scope: String { binding.localOnly ? String(localized: "This Mac only") : String(localized: "Network") }
    var ending: ProgramEnding? {
        guard member.key == id.process else { return nil }
        if group.ending == .quit { return group.applicationPID == member.key.pid ? .quit : nil }
        return group.stoppableMembers.contains(member) ? .stop : nil
    }

    var service: String? {
        switch number {
        case 22: "SSH"
        case 80, 8000, 8080, 8888: "HTTP"
        case 443, 8443: "HTTPS"
        case 3000, 3001, 4200, 5173: String(localized: "Dev server")
        case 3306: "MySQL"
        case 5432: "PostgreSQL"
        case 6379: "Redis"
        case 27017: "MongoDB"
        default: nil
        }
    }

    func matches(_ query: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespaces)
        return term.isEmpty || String(number).contains(term) || group.name.localizedStandardContains(term)
            || service?.localizedStandardContains(term) == true
    }

    static func list(_ bindings: [PortBinding], in groups: [ProcessGroup],
                     isApplication: (ProcessGroup) -> Bool = { _ in false }) -> [Self] {
        let wanted = Set(bindings.map(\.id.process))
        var owners: [ProcessKey: (ProcessGroup, ProcessMember)] = [:]
        for group in groups where group.role != .otherUser {
            for member in group.members where wanted.contains(member.key) {
                // Another instance of the same bundle can own the socket. A helper must never quit the group owner.
                var target = group
                if group.role == .app, group.ending == .quit, group.applicationPID != member.key.pid {
                    target.applicationPID = member.key.pid
                    if !isApplication(target) { target = group }
                }
                owners[member.key] = (target, member)
            }
        }
        return bindings.compactMap { binding in
            guard let (group, member) = owners[binding.id.process] else { return nil }
            return Self(binding: binding, group: group, member: member)
        }
    }
}

extension ProcessControl {
    /// Keep the handle we checked. Looking up the group again could pick a different instance of the same app.
    func quit(_ port: ListeningPort) -> Bool {
        guard port.ending == .quit, let application = calls.application(of: port.group),
              running(port.member) != nil else { return false }
        restore(port.group.id)
        return application.terminate()
    }
}
