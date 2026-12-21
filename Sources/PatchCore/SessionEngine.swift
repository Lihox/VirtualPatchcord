import Foundation

public enum Cmd {
    public static let ifconfig = "/sbin/ifconfig"
    public static let route = "/sbin/route"
    public static let multicastNet = "239.255.0.0/16"

    public static func isSessionIface(_ s: String) -> Bool {
        s.range(of: "^(feth|bridge)[0-9]{1,6}$", options: .regularExpression) != nil
    }
}

public protocol CommandRunner { func run(_ argv: [String]) -> (status: Int32, out: String) }

public struct SystemRunner: CommandRunner {
    public init() {}
    public func run(_ argv: [String]) -> (status: Int32, out: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: argv[0]); p.arguments = Array(argv.dropFirst())
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
        do { try p.run() } catch { return (127, "\(error)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

public struct EngineError: Error, CustomStringConvertible {
    public let description: String
    public init(description: String) { self.description = description }
}

/// Строит и разбирает топологию. Работает только с именами, полученными от системы в этой сессии.
public final class SessionEngine {
    private let runner: CommandRunner
    private let log: (String) -> Void
    private let services: NetworkServiceManager?
    private let validateEthernet: (PhysicalEthernet, [Int]) -> String?
    private let journal: ((SessionInterfaces) throws -> Void)?
    private let sameDevice: (PhysicalEthernet) -> Bool
    private let identity: ((String) -> OwnedInterface?)?
    public private(set) var ifaces = SessionInterfaces()

    public init(runner: CommandRunner, services: NetworkServiceManager? = nil, log: @escaping (String) -> Void = { _ in }, validateEthernet: @escaping (PhysicalEthernet, [Int]) -> String? = PhysicalEthernet.rejection, journal: ((SessionInterfaces) throws -> Void)? = nil, sameDevice: @escaping (PhysicalEthernet) -> Bool = { selected in
        PhysicalEthernet.discover().contains { $0.id == selected.id && $0.bsdName == selected.bsdName }
    }, identity: ((String) -> OwnedInterface?)? = nil) {
        self.runner = runner; self.services = services; self.log = log; self.validateEthernet = validateEthernet; self.journal = journal; self.sameDevice = sameDevice
        self.identity = identity
    }

    @discardableResult
    private func exec(_ argv: [String]) -> (status: Int32, out: String) {
        log("$ " + argv.joined(separator: " "))
        let r = runner.run(argv)
        let o = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        if r.status != 0 { log("  код \(r.status): \(o)") }
        return r
    }

    private func must(_ argv: [String]) throws {
        if exec(argv).status != 0 { throw EngineError(description: "Команда не выполнена: " + argv.dropFirst().joined(separator: " ")) }
    }

    private func create(_ kind: String) throws -> String {
        let r = exec([Cmd.ifconfig, kind, "create"])
        let name = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard r.status == 0, Cmd.isSessionIface(name), name.hasPrefix(kind) else {
            throw EngineError(description: "Не удалось создать \(kind)")
        }
        return name
    }

    private func recordCreated(_ name: String) throws {
        if let identity {
            guard let owned = identity(name) else { throw EngineError(description: "Не удалось определить принадлежность \(name)") }
            ifaces.ownership = (ifaces.ownership ?? [:]).merging([name: owned]) { _, new in new }
        }
        try journal?(ifaces)
    }

    private func configureMAC(_ name: String, _ mac: String) throws {
        if let current = ifaces.ownership?[name] {
            ifaces.ownership?[name] = OwnedInterface(index: current.index, mac: mac.lowercased())
            try journal?(ifaces)
            do { try must([Cmd.ifconfig, name, "lladdr", mac]) }
            catch {
                if identity?(name) == current {
                    ifaces.ownership?[name] = current
                    try journal?(ifaces)
                }
                throw error
            }
            guard identity?(name) == ifaces.ownership?[name] else {
                throw EngineError(description: "Не удалось подтвердить MAC \(name)")
            }
        } else {
            try must([Cmd.ifconfig, name, "lladdr", mac])
        }
    }

    public func apply(_ req: HelperRequest) throws {
        if let physical = req.physicalEthernet {
            if let reason = validateEthernet(physical, req.adapters.map(\.mtu)) { throw EngineError(description: reason) }
            guard journal != nil else { throw EngineError(description: "Журнал восстановления Ethernet недоступен") }
        }
        guard teardown() else { throw EngineError(description: "Не удалось завершить очистку предыдущей сессии") }
        do {
            let n = req.adapters.count
            if n == 2 && req.physicalEthernet == nil {
                // Два адаптера: прямой «виртуальный патчкорд».
                for _ in 0..<2 {
                    let name = try create("feth"); ifaces.clients.append(name)
                    try recordCreated(name)
                }
                try must([Cmd.ifconfig, ifaces.clients[0], "peer", ifaces.clients[1]])
            } else {
                // 3–5: каждый клиент парой peer к служебному порту, порты собраны в bridge (L2-хаб).
                for _ in 0..<n {
                    let c = try create("feth"); ifaces.clients.append(c); try recordCreated(c)
                    let p = try create("feth"); ifaces.ports.append(p); try recordCreated(p)
                    if req.physicalEthernet != nil {
                        try must([Cmd.ifconfig, p, "mtu", String(req.adapters[ifaces.ports.count - 1].mtu)])
                    }
                    try must([Cmd.ifconfig, c, "peer", p])
                }
                for p in ifaces.ports { try must([Cmd.ifconfig, p, "up"]) }
                let br = try create("bridge"); ifaces.bridge = br
                try recordCreated(br)
                var add = [Cmd.ifconfig, br]
                for p in ifaces.ports { add += ["addm", p] }
                try must(add + ["up"])
                if req.physicalEthernet != nil, identity != nil {
                    ifaces.ownership?[br] = identity?(br)
                    try configureMAC(br, Validation.randomMAC())
                }
            }
            for (c, a) in zip(ifaces.clients, req.adapters) {
                if !a.mac.isEmpty { try configureMAC(c, a.mac) }
                try must([Cmd.ifconfig, c, "mtu", String(a.mtu)])
                try must([Cmd.ifconfig, c, "inet", a.ip, "netmask", a.mask, "broadcast", a.broadcast, "up"])
            }
            if req.multicastToFirst {
                let c = ifaces.clients[0]
                try must([Cmd.route, "-n", "add", "-net", Cmd.multicastNet, "-interface", c])
                ifaces.multicastRouteIface = c
                try journal?(ifaces)
            }
            // Сетевые службы: без них адаптеры не видны программам, читающим SystemConfiguration.
            // Сбой не фатален: патчкорд работает и без службы, но об этом пишем в журнал.
            if let sm = services {
                for (c, a) in zip(ifaces.clients, req.adapters) {
                    let name = ServiceNaming.name(label: a.label, iface: c)
                    let id = UUID()
                    if identity != nil {
                        ifaces.services.append(id.uuidString)
                        try journal?(ifaces)
                    }
                    if let created = sm.create(bsd: c, name: name, ip: a.ip, mask: a.mask, id: id) {
                        if !ifaces.services.contains(created) { ifaces.services.append(created) }
                        try journal?(ifaces)
                    } else {
                        if identity != nil, sm.remove(ids: [id.uuidString]) {
                            ifaces.services.removeAll { $0 == id.uuidString }
                            try journal?(ifaces)
                        }
                        log("⚠ Сетевая служба для \(c) не создана: адаптер работает, но может быть не виден в списках сетей")
                    }
                }
            }
            if let physical = req.physicalEthernet, let bridge = ifaces.bridge {
                if let reason = validateEthernet(physical, req.adapters.map(\.mtu)) { throw EngineError(description: reason) }
                guard ownsExistingInterfaces() else { throw EngineError(description: "Не удалось подтвердить принадлежность моста") }
                ifaces.physicalEthernet = physical
                try journal?(ifaces)
                try must([Cmd.ifconfig, bridge, "addm", physical.bsdName])
                guard bridgeContains(bridge, member: physical.bsdName) == true else {
                    throw EngineError(description: "Не удалось проверить подключение Ethernet")
                }
            }
        } catch {
            teardown()
            throw error
        }
    }

    /// Удаляет только то, что создала эта сессия.
    private func bridgeContains(_ bridge: String, member: String) -> Bool? {
        let result = exec([Cmd.ifconfig, bridge])
        guard result.status == 0 else { return nil }
        return result.out.components(separatedBy: .newlines).contains { line in
            let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            return words.count >= 2 && words[0] == "member:" && words[1] == Substring(member)
        }
    }

    @discardableResult
    public func detachEthernet() -> Bool {
        guard let physical = ifaces.physicalEthernet else { return true }
        guard let bridge = ifaces.bridge, Cmd.isSessionIface(bridge), bridge.hasPrefix("bridge"), journal != nil else { return false }
        guard ownsExistingInterfaces() else { return false }
        let members = bridgeContains(bridge, member: physical.bsdName)
        guard let present = members ?? (identity != nil && interfaceNames()?.contains(bridge) == false ? false : nil) else { return false }
        if present {
            guard sameDevice(physical) else { return false }
            guard exec([Cmd.ifconfig, bridge, "deletem", physical.bsdName]).status == 0,
                  bridgeContains(bridge, member: physical.bsdName) == false else { return false }
        }
        ifaces.physicalEthernet = nil
        do { try journal?(ifaces) } catch { ifaces.physicalEthernet = physical; return false }
        return true
    }

    public func restore(_ saved: SessionInterfaces) { ifaces = saved }

    private func interfaceNames() -> Set<String>? {
        let result = exec([Cmd.ifconfig, "-l"])
        guard result.status == 0 else { return nil }
        return Set(result.out.split(whereSeparator: \.isWhitespace).map(String.init))
    }

    private func ownsExistingInterfaces() -> Bool {
        guard let identity, !ifaces.all.isEmpty else { return true }
        guard let existing = interfaceNames() else { return false }
        return ifaces.all.allSatisfy { name in
            guard Cmd.isSessionIface(name) else { return false }
            guard existing.contains(name) else { return true }
            guard let owned = ifaces.ownership?[name] else { return false }
            return identity(name) == owned
        }
    }

    @discardableResult
    public func teardown() -> Bool {
        guard ownsExistingInterfaces(), detachEthernet() else { return false }
        if let sm = services {
            if identity == nil { sm.removeAll() }
            else if !sm.remove(ids: ifaces.services) { return false }
        }
        if let r = ifaces.multicastRouteIface, Cmd.isSessionIface(r) {
            guard exec([Cmd.route, "-n", "delete", "-net", Cmd.multicastNet, "-interface", r]).status == 0 else { return false }
            ifaces.multicastRouteIface = nil
        }
        var ok = true
        guard let existing = interfaceNames() else { return false }
        for n in ifaces.all.reversed() where Cmd.isSessionIface(n) {
            if let identity {
                guard existing.contains(n) else { continue }
                guard let owned = ifaces.ownership?[n], identity(n) == owned else { return false }
            }
            if exec([Cmd.ifconfig, n, "destroy"]).status != 0 { ok = false }
        }
        let remaining = exec([Cmd.ifconfig, "-l"])
        guard remaining.status == 0 else { return false }
        let names = Set(remaining.out.split(whereSeparator: { $0.isWhitespace }).map(String.init))
        if ifaces.all.contains(where: names.contains) { return false }
        if !ok { log("Интерфейсы уже отсутствуют") }
        let previous = ifaces
        ifaces = SessionInterfaces()
        do { try journal?(ifaces) } catch { ifaces = previous; return false }
        return true
    }

    /// Очистка «осиротевших» интерфейсов по списку из state-файла.
    public static func destroy(names: [String], routeIface: String?, runner: CommandRunner, services: NetworkServiceManager? = nil, log: @escaping (String) -> Void = { _ in }) {
        let e = SessionEngine(runner: runner, services: services, log: log)
        e.ifaces.multicastRouteIface = routeIface
        e.ifaces.clients = names.filter(Cmd.isSessionIface)
        e.teardown()
    }
}
