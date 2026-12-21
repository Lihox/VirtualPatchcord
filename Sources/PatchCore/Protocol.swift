import Foundation

/// Только проверенные поля: метки и имена профилей в root-helper не передаются вообще.
public struct HelperAdapter: Codable, Equatable {
    public var ip: String
    public var mask: String       // точечная запись
    public var broadcast: String
    public var mtu: Int
    public var mac: String        // "" = системный
    public var label: String      // имя сетевой службы; в shell не попадает

    public init(ip: String, mask: String, broadcast: String, mtu: Int, mac: String, label: String = "Узел") {
        self.ip = ip; self.mask = mask; self.broadcast = broadcast; self.mtu = mtu; self.mac = mac; self.label = label
    }

    public init(_ a: AdapterConfig) {
        self.init(ip: a.ip, mask: Validation.normalizeMask(a.mask) ?? a.mask,
                  broadcast: a.effectiveBroadcast, mtu: a.mtu, mac: a.mac.lowercased(),
                  label: a.label.isEmpty || Validation.labelError(a.label) != nil ? "Узел" : a.label)
    }
}

public struct HelperRequest: Codable, Equatable {
    public enum Command: String, Codable { case apply, teardown, shutdown, detachEthernet }
    public var cmd: Command
    public var seq: Int
    public var adapters: [HelperAdapter]
    public var multicastToFirst: Bool
    public var physicalEthernet: PhysicalEthernet?

    public init(cmd: Command, seq: Int, adapters: [HelperAdapter] = [], multicastToFirst: Bool = false, physicalEthernet: PhysicalEthernet? = nil) {
        self.cmd = cmd; self.seq = seq; self.adapters = adapters; self.multicastToFirst = multicastToFirst; self.physicalEthernet = physicalEthernet
    }

    public init(apply p: Profile, seq: Int, physicalEthernet: PhysicalEthernet? = nil) {
        self.init(cmd: .apply, seq: seq, adapters: p.adapters.map(HelperAdapter.init), multicastToFirst: p.bindMulticastToFirst, physicalEthernet: physicalEthernet)
    }

    /// Повторная проверка на стороне root: nil — запрос безопасен.
    public func validationError() -> String? {
        guard cmd == .apply else { return nil }
        if let p = physicalEthernet, (p.bsdName.range(of: "^en[0-9]{1,6}$", options: .regularExpression) == nil || p.registryID == 0) { return "Некорректный Ethernet" }
        guard (Profile.minAdapters...Profile.maxAdapters).contains(adapters.count) else { return "Число адаптеров должно быть от 2 до 5" }
        var ips = Set<UInt32>(), macs = Set<String>()
        for a in adapters {
            guard Validation.normalizeMask(a.mask) == a.mask else { return "Некорректная маска" }
            if let e = Validation.addressError(ip: a.ip, mask: a.mask) { return e }
            if let e = Validation.broadcastError(a.broadcast, ip: a.ip, mask: a.mask) { return e }
            if let e = Validation.mtuError(a.mtu) { return e }
            if let e = Validation.macError(a.mac) { return e }
            if let e = Validation.labelError(a.label) { return e }
            guard ips.insert(Validation.parseIPv4(a.ip) ?? 0).inserted else { return "Дублирующийся IP" }
            if !a.mac.isEmpty, !macs.insert(a.mac).inserted { return "Дублирующийся MAC" }
        }
        return nil
    }
}

public struct SessionInterfaces: Codable, Equatable {
    public var clients: [String] = []
    public var ports: [String] = []
    public var bridge: String?
    public var multicastRouteIface: String?
    public var physicalEthernet: PhysicalEthernet?
    public var ownership: [String: OwnedInterface]?
    public var services: [String] = []   // id созданных сетевых служб
    public init() {}
    public var all: [String] { clients + ports + (bridge.map { [$0] } ?? []) }
}

public struct OwnedInterface: Codable, Equatable {
    public let index: UInt32
    public let mac: String

    public init(index: UInt32, mac: String) {
        self.index = index
        self.mac = mac
    }

    public static func read(_ name: String) -> Self? {
        let index = if_nametoindex(name)
        guard index != 0 else { return nil }
        let result = SystemRunner().run([Cmd.ifconfig, name])
        guard result.status == 0, if_nametoindex(name) == index else { return nil }
        for line in result.out.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            if fields.count == 2, fields[0] == "ether", Validation.macError(String(fields[1])) == nil {
                return Self(index: index, mac: String(fields[1]).lowercased())
            }
        }
        return nil
    }
}

/// Состояние сессии: root-helper пишет его в /tmp/virtualpatchcord_state.json, GUI читает.
public struct SessionState: Codable, Equatable {
    public static let statePath = "/tmp/virtualpatchcord_state.json"
    public static let logPath = "/tmp/virtualpatchcord_helper.log"
    public static func fifoPath(uid: UInt32) -> String { "/var/run/virtualpatchcord.\(uid).ctl" }

    public var helperPid: Int32
    public var guiPid: Int32
    public var uid: UInt32
    public var boot: Int
    public var status: String      // idle | ready | error | stopped
    public var message: String
    public var seq: Int
    public var ifaces: SessionInterfaces

    public init(helperPid: Int32, guiPid: Int32, uid: UInt32, status: String = "idle", message: String = "", seq: Int = 0) {
        self.helperPid = helperPid; self.guiPid = guiPid; self.uid = uid; self.boot = Self.bootTime()
        self.status = status; self.message = message; self.seq = seq; self.ifaces = SessionInterfaces()
    }

    /// Время загрузки системы: после перезагрузки имена feth* из старого state-файла уже ничьи.
    public static func bootTime() -> Int {
        var tv = timeval(); var size = MemoryLayout<timeval>.size
        sysctlbyname("kern.boottime", &tv, &size, nil, 0)
        return tv.tv_sec
    }

    public static func load() -> SessionState? {
        guard let d = FileManager.default.contents(atPath: statePath) else { return nil }
        return try? JSONDecoder().decode(SessionState.self, from: d)
    }
}

/// Сборка команд для запуска root-процесса через диалог администратора.
public enum Admin {
    public static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    public static func appleScriptLiteral(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    public static func launchCommand(helper: String, guiPid: Int32, uid: UInt32) -> String {
        "\(shellQuote(helper)) --run --pid \(guiPid) --uid \(uid) >/tmp/virtualpatchcord_launch.log 2>&1 &"
    }

    /// nil, если среди имён есть что-то, кроме `fethN`/`bridgeN`.
    public static func cleanupCommand(helper: String, ifaces: [String], routeIface: String?) -> String? {
        guard !ifaces.isEmpty, ifaces.allSatisfy(Cmd.isSessionIface), routeIface.map(Cmd.isSessionIface) ?? true else { return nil }
        var c = "\(shellQuote(helper)) --cleanup " + ifaces.joined(separator: " ")
        if let r = routeIface { c += " --route \(r)" }
        return c
    }

    public static func appleScript(command: String, prompt: String) -> String {
        "do shell script \(appleScriptLiteral(command)) with administrator privileges with prompt \(appleScriptLiteral(prompt))"
    }
}
