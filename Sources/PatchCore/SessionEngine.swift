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
}

/// Строит и разбирает топологию. Работает только с именами, полученными от системы в этой сессии.
public final class SessionEngine {
    private let runner: CommandRunner
    private let log: (String) -> Void
    private let services: NetworkServiceManager?
    public private(set) var ifaces = SessionInterfaces()

    public init(runner: CommandRunner, services: NetworkServiceManager? = nil, log: @escaping (String) -> Void = { _ in }) {
        self.runner = runner; self.services = services; self.log = log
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

    public func apply(_ req: HelperRequest) throws {
        teardown()
        do {
            let n = req.adapters.count
            if n == 2 {
                // Два адаптера: прямой «виртуальный патчкорд».
                for _ in 0..<2 { ifaces.clients.append(try create("feth")) }
                try must([Cmd.ifconfig, ifaces.clients[0], "peer", ifaces.clients[1]])
            } else {
                // 3–5: каждый клиент парой peer к служебному порту, порты собраны в bridge (L2-хаб).
                for _ in 0..<n {
                    let c = try create("feth"); ifaces.clients.append(c)
                    let p = try create("feth"); ifaces.ports.append(p)
                    try must([Cmd.ifconfig, c, "peer", p])
                }
                for p in ifaces.ports { try must([Cmd.ifconfig, p, "up"]) }
                let br = try create("bridge"); ifaces.bridge = br
                var add = [Cmd.ifconfig, br]
                for p in ifaces.ports { add += ["addm", p] }
                try must(add + ["up"])
            }
            for (c, a) in zip(ifaces.clients, req.adapters) {
                if !a.mac.isEmpty { try must([Cmd.ifconfig, c, "lladdr", a.mac]) }
                try must([Cmd.ifconfig, c, "mtu", String(a.mtu)])
                try must([Cmd.ifconfig, c, "inet", a.ip, "netmask", a.mask, "broadcast", a.broadcast, "up"])
            }
            if req.multicastToFirst {
                let c = ifaces.clients[0]
                try must([Cmd.route, "-n", "add", "-net", Cmd.multicastNet, "-interface", c])
                ifaces.multicastRouteIface = c
            }
            // Сетевые службы: без них адаптеры не видны программам, читающим SystemConfiguration.
            // Сбой не фатален: патчкорд работает и без службы, но об этом пишем в журнал.
            if let sm = services {
                for (c, a) in zip(ifaces.clients, req.adapters) {
                    if let id = sm.create(bsd: c, name: ServiceNaming.name(label: a.label, iface: c), ip: a.ip, mask: a.mask) {
                        ifaces.services.append(id)
                    } else {
                        log("⚠ Сетевая служба для \(c) не создана: адаптер работает, но может быть не виден в списках сетей")
                    }
                }
            }
        } catch {
            teardown()
            throw error
        }
    }

    /// Удаляет только то, что создала эта сессия.
    public func teardown() {
        if let sm = services { sm.removeAll() }
        if let r = ifaces.multicastRouteIface, Cmd.isSessionIface(r) {
            exec([Cmd.route, "-n", "delete", "-net", Cmd.multicastNet, "-interface", r])
        }
        for n in ifaces.all.reversed() where Cmd.isSessionIface(n) { exec([Cmd.ifconfig, n, "destroy"]) }
        ifaces = SessionInterfaces()
    }

    /// Очистка «осиротевших» интерфейсов по списку из state-файла.
    public static func destroy(names: [String], routeIface: String?, runner: CommandRunner, services: NetworkServiceManager? = nil, log: @escaping (String) -> Void = { _ in }) {
        let e = SessionEngine(runner: runner, services: services, log: log)
        e.ifaces.multicastRouteIface = routeIface
        e.ifaces.clients = names.filter(Cmd.isSessionIface)
        e.teardown()
    }
}
