import Foundation
import Testing
@testable import PatchCore

final class FakeRunner: CommandRunner {
    var calls = [[String]]()
    var counter = 100
    var listedInterfaces = ""
    var failOn: (([String]) -> Bool)?
    func run(_ argv: [String]) -> (status: Int32, out: String) {
        calls.append(argv)
        if failOn?(argv) == true { return (1, "boom") }
        if argv == [Cmd.ifconfig, "-l"] { return (0, listedInterfaces) }
        if argv.count == 3, argv[2] == "create" { counter += 1; return (0, "\(argv[1])\(counter)\n") }
        return (0, "")
    }
    func lines() -> [String] { calls.map { $0.dropFirst().joined(separator: " ") } }
}

final class FakeBridgeRunner: CommandRunner {
    var calls = [[String]]()
    var counter = 0
    var member = false
    var failDetach = false
    var failAttach = false
    func run(_ argv: [String]) -> (status: Int32, out: String) {
        calls.append(argv)
        if argv.count == 3 && argv[2] == "create" { counter += 1; return (0, "\(argv[1])\(counter)") }
        if argv.contains("addm") && argv.last == "en7" {
            member = true
            if failAttach { return (1, "error") }
        }
        if argv.contains("deletem") { if failDetach { return (1, "error") }; member = false }
        if argv.count == 2 && argv[1].hasPrefix("bridge") { return (0, member ? "member: en7 flags=3" : "") }
        return (0, "")
    }
}

@Suite struct ValidationTests {
    @Test func maskForms() {
        #expect(Validation.normalizeMask("/8") == "255.0.0.0")
        #expect(Validation.normalizeMask("24") == "255.255.255.0")
        #expect(Validation.normalizeMask("255.255.0.0") == "255.255.0.0")
        #expect(Validation.normalizeMask("255.0.255.0") == nil)
        #expect(Validation.normalizeMask("0.0.0.0") == nil)
        #expect(Validation.normalizeMask("/31") == nil)
        #expect(Validation.normalizeMask("255.0.0.0; reboot") == nil)
    }

    @Test func addressRules() {
        #expect(Validation.addressError(ip: "2.0.0.1", mask: "255.0.0.0") == nil)
        for bad in ["0.0.0.0", "255.255.255.255", "127.0.0.1", "224.0.0.1", "2.0.0.0", "2.255.255.255", "01.2.3.4", "1.2.3", "1.2.3.4 ", "a.b.c.d"] {
            #expect(Validation.addressError(ip: bad, mask: "255.0.0.0") != nil, "\(bad)")
        }
    }

    @Test func broadcastAuto() {
        #expect(Validation.broadcast(ip: "2.0.0.1", mask: "/8") == "2.255.255.255")
        #expect(Validation.broadcast(ip: "192.168.100.3", mask: "255.255.255.0") == "192.168.100.255")
    }

    @Test func mac() {
        #expect(Validation.macError("") == nil)
        #expect(Validation.macError(Validation.randomMAC()) == nil)
        #expect(Validation.randomMAC().hasPrefix("02:"))
        #expect(Validation.macError("01:00:5e:00:00:01") != nil)
        #expect(Validation.macError("02:00:00:00:00") != nil)
        #expect(Validation.macError("zz:00:00:00:00:00") != nil)
    }

    @Test func mtu() {
        #expect(Validation.mtuError(1500) == nil)
        #expect(Validation.mtuError(575) != nil)
        #expect(Validation.mtuError(9001) != nil)
    }

    @Test func duplicatesInProfile() {
        var p = Profile.presets[1]
        p.adapters[1].ip = p.adapters[0].ip
        p.adapters[0].mac = "02:00:00:00:00:01"; p.adapters[2].mac = "02:00:00:00:00:01"
        let i = Validation.issues(p)
        #expect(i[p.adapters[0].id]!.contains("Дублирующийся IP в профиле"))
        #expect(i[p.adapters[2].id]!.contains("Дублирующийся MAC в профиле"))
    }

    @Test func presetsAreValid() {
        for p in Profile.presets { #expect(Validation.issues(p).isEmpty, "\(p.name)") }
        #expect(Profile.presets.map { $0.adapters.count } == [2, 3, 4])
    }

    @Test func setCountAndAutofill() {
        var p = Profile.presets[0]
        p.setCount(5)
        #expect(p.adapters.map(\.ip) == ["2.0.0.1", "2.0.0.2", "2.0.0.3", "2.0.0.4", "2.0.0.5"])
        p.setCount(9); #expect(p.adapters.count == 5)
        p.adapters[2].ip = "2.0.0.50"; p.autofillIPs(after: 2)
        #expect(Array(p.adapters.map(\.ip).suffix(2)) == ["2.0.0.51", "2.0.0.52"])
        p.setCount(1); #expect(p.adapters.count == 2)
    }
}

@Suite struct EngineTests {
    private func request(_ n: Int, mc: Bool = false, mac: String = "") -> HelperRequest {
        var p = Profile(name: "t", adapters: (1...n).map { AdapterConfig(label: "a", ip: "10.0.0.\($0)", mac: $0 == 1 ? mac : "") })
        p.bindMulticastToFirst = mc
        return HelperRequest(apply: p, seq: 1)
    }

    @Test func twoAdaptersDirectPeer() throws {
        let r = FakeRunner(); let e = SessionEngine(runner: r)
        try e.apply(request(2))
        #expect(e.ifaces.clients == ["feth101", "feth102"])
        #expect(e.ifaces.bridge == nil)
        #expect(r.lines().contains("feth101 peer feth102"))
        #expect(r.lines().contains("feth101 inet 10.0.0.1 netmask 255.0.0.0 broadcast 10.255.255.255 up"))
    }

    @Test func fiveAdaptersUseBridge() throws {
        let r = FakeRunner(); let e = SessionEngine(runner: r)
        try e.apply(request(5))
        #expect(e.ifaces.clients.count == 5 && e.ifaces.ports.count == 5)
        let br = try #require(e.ifaces.bridge)
        let add = try #require(r.lines().first { $0.hasPrefix("\(br) addm") })
        for p in e.ifaces.ports { #expect(add.contains("addm \(p)")) }
        #expect(add.hasSuffix("up"))
        for (c, p) in zip(e.ifaces.clients, e.ifaces.ports) { #expect(r.lines().contains("\(c) peer \(p)")) }
    }

    @Test func teardownDestroysOnlyOwnInterfaces() throws {
        let r = FakeRunner(); let e = SessionEngine(runner: r)
        try e.apply(request(3, mc: true))
        let own = Set(e.ifaces.all)
        r.calls.removeAll()
        e.teardown()
        let destroyed = r.calls.filter { $0.last == "destroy" }.map { $0[1] }
        #expect(Set(destroyed) == own)
        #expect(r.lines().contains { $0.hasPrefix("-n delete -net 239.255.0.0/16 -interface") })
        #expect(e.ifaces.all.isEmpty)
    }

    @Test func failureRollsBack() {
        let r = FakeRunner(); r.failOn = { $0.contains("inet") }
        let e = SessionEngine(runner: r)
        #expect(throws: EngineError.self) { try e.apply(request(3)) }
        #expect(e.ifaces.all.isEmpty)
        #expect(r.calls.filter { $0.last == "destroy" }.count == 7)  // 3 клиента + 3 порта + bridge
    }

    @Test func multicastRouteAndMAC() throws {
        let r = FakeRunner(); let e = SessionEngine(runner: r)
        try e.apply(request(2, mc: true, mac: "02:aa:bb:cc:dd:ee"))
        #expect(r.lines().contains("feth101 lladdr 02:aa:bb:cc:dd:ee"))
        #expect(r.lines().contains("-n add -net 239.255.0.0/16 -interface feth101"))
    }

    @Test func physicalRequestFailsClosedWithoutChangingExistingSession() throws {
        let r = FakeRunner(); let e = SessionEngine(runner: r)
        try e.apply(request(2))
        let previous = e.ifaces
        r.calls.removeAll()
        var req = request(2)
        req.physicalEthernet = PhysicalEthernet(name: "Ethernet", bsdName: "en7", registryID: 1)
        #expect(throws: EngineError.self) { try e.apply(req) }
        #expect(e.ifaces == previous)
        #expect(r.calls.isEmpty)
    }

    @Test func physicalBridgeDetachAndRetry() throws {
        let r = FakeBridgeRunner()
        var saved = SessionInterfaces()
        let e = SessionEngine(runner: r, validateEthernet: { _, _ in nil }, journal: { saved = $0 }, sameDevice: { _ in true })
        var req = request(2); req.physicalEthernet = PhysicalEthernet(name: "Ethernet", bsdName: "en7", registryID: 1)
        try e.apply(req)
        #expect(e.ifaces.clients.count == 2 && e.ifaces.ports.count == 2 && r.member)
        #expect(saved.physicalEthernet == req.physicalEthernet)
        r.failDetach = true
        #expect(!e.teardown())
        #expect(e.ifaces.physicalEthernet != nil && saved.physicalEthernet != nil)
        r.failDetach = false
        #expect(e.detachEthernet())
        #expect(!r.member && e.ifaces.clients.count == 2 && saved.physicalEthernet == nil)
        #expect(e.teardown())
        #expect(!r.calls.contains { $0.count > 2 && $0[1] == "en7" })
    }

    @Test func physicalBridgeRollsBackAfterPartialAttach() {
        let r = FakeBridgeRunner(); r.failAttach = true
        let e = SessionEngine(runner: r, validateEthernet: { _, _ in nil }, journal: { _ in }, sameDevice: { _ in true })
        var req = request(2); req.physicalEthernet = PhysicalEthernet(name: "Ethernet", bsdName: "en7", registryID: 1)
        #expect(throws: EngineError.self) { try e.apply(req) }
        #expect(!r.member && e.ifaces.all.isEmpty)
        #expect(r.calls.contains { $0.contains("deletem") })
    }

    @Test func recoveryRefusesReusedVirtualName() {
        let listing = FakeRunner()
        listing.listedInterfaces = "feth7"
        let engine = SessionEngine(runner: listing, identity: { _ in
            OwnedInterface(index: 12, mac: "02:00:00:00:00:12")
        })
        var saved = SessionInterfaces()
        saved.clients = ["feth7"]
        saved.ownership = ["feth7": OwnedInterface(index: 11, mac: "02:00:00:00:00:12")]
        engine.restore(saved)
        #expect(!engine.teardown())
        #expect(engine.ifaces == saved)
        #expect(listing.calls == [[Cmd.ifconfig, "-l"]])
    }

    @Test func cleanupRefusesForeignNames() {
        #expect(Admin.cleanupCommand(helper: "/x", ifaces: ["feth1", "en0"], routeIface: nil) == nil)
        #expect(Admin.cleanupCommand(helper: "/x", ifaces: ["feth1; reboot"], routeIface: nil) == nil)
        #expect(Admin.cleanupCommand(helper: "/x", ifaces: ["feth1", "bridge0"], routeIface: "feth1") != nil)
        let r = FakeRunner()
        SessionEngine.destroy(names: ["en0", "feth9"], routeIface: nil, runner: r)
        #expect(r.calls.filter { $0.last == "destroy" } == [[Cmd.ifconfig, "feth9", "destroy"]])
    }
}

@Suite struct ProtocolTests {
    @Test func helperRejectsTamperedRequest() {
        var req = HelperRequest(apply: Profile.presets[0], seq: 1)
        #expect(req.validationError() == nil)
        req.adapters[0].ip = "1.2.3.4; reboot"; #expect(req.validationError() != nil)
        req = HelperRequest(apply: Profile.presets[0], seq: 1)
        req.adapters[0].mask = "/8"; #expect(req.validationError() != nil)   // helper принимает только точечную маску
        req = HelperRequest(apply: Profile.presets[0], seq: 1); req.adapters.removeLast()
        #expect(req.validationError() != nil)
    }

    @Test func shellAndAppleScriptQuoting() {
        #expect(Admin.shellQuote("/A b/it's") == "'/A b/it'\\''s'")
        #expect(Admin.appleScriptLiteral("a\"b\\c") == "\"a\\\"b\\\\c\"")
        let c = Admin.launchCommand(helper: "/Apps/Виртуальный патчкорд.app/h", guiPid: 12, uid: 501)
        #expect(c == "'/Apps/Виртуальный патчкорд.app/h' --run --pid 12 --uid 501 >/tmp/virtualpatchcord_launch.log 2>&1 &")
    }

    @Test func profileStoreRoundTripAndFallback() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("vp-\(UUID().uuidString)/profiles.json")
        let s = ProfileStore(url: url)
        #expect(s.load().count == 3)
        var p = Profile.presets; p[0].name = "X"
        #expect(p[0].physicalEthernetEnabled == nil)
        p[1].physicalEthernetEnabled = true
        try s.save(p)
        #expect(s.load()[0].name == "X")
        #expect(s.load()[1].physicalEthernetEnabled == true)
        try Data("{broken".utf8).write(to: url)
        #expect(s.load().count == 3)
        let exp = url.deletingLastPathComponent().appendingPathComponent("e.json")
        try ProfileStore.export(p[1], to: exp)
        let imp = try ProfileStore.importProfile(from: exp)
        #expect(imp.name == p[1].name && imp.id != p[1].id)
        #expect(imp.physicalEthernetEnabled == nil)
    }

    @Test func monitorSeesLoopback() {
        #expect(InterfaceMonitor.read()["lo0"] != nil)
    }
}

final class FakeServices: NetworkServiceManager {
    var created = [(bsd: String, name: String, ip: String, mask: String)]()
    var removeCalls = 0
    var failFor: String?
    func create(bsd: String, name: String, ip: String, mask: String) -> String? {
        if bsd == failFor { return nil }
        created.append((bsd, name, ip, mask)); return "SID-\(bsd)"
    }
    func removeAll() -> Int { removeCalls += 1; return created.count }
}

@Suite struct ServiceTests {
    private func request(_ n: Int) -> HelperRequest {
        let p = Profile(name: "t", adapters: (1...n).map { AdapterConfig(label: "Роль \($0)", ip: "10.0.0.\($0)") })
        return HelperRequest(apply: p, seq: 1)
    }

    @Test func serviceCreatedForEveryClientOnly() throws {
        let s = FakeServices(); let e = SessionEngine(runner: FakeRunner(), services: s)
        try e.apply(request(3))
        #expect(s.created.map(\.bsd) == e.ifaces.clients)           // только клиенты, не служебные порты
        #expect(s.created[0].name == "VP · Роль 1 (\(e.ifaces.clients[0]))")
        #expect(s.created[1].ip == "10.0.0.2" && s.created[1].mask == "255.0.0.0")
        #expect(e.ifaces.services.count == 3)
    }

    @Test func serviceFailureIsNotFatal() throws {
        let s = FakeServices(); s.failFor = "feth102"
        var lines = [String]()
        let e = SessionEngine(runner: FakeRunner(), services: s, log: { lines.append($0) })
        try e.apply(request(2))
        #expect(e.ifaces.clients.count == 2 && e.ifaces.services.count == 1)
        #expect(lines.contains { $0.contains("⚠") && $0.contains("feth102") })
    }

    @Test func servicesRemovedOnTeardown() throws {
        let s = FakeServices(); let e = SessionEngine(runner: FakeRunner(), services: s)
        try e.apply(request(2))
        let before = s.removeCalls
        e.teardown()
        #expect(s.removeCalls == before + 1)
        #expect(e.ifaces.services.isEmpty)
    }

    @Test func dirtyLabelFallsBack() {
        var a = AdapterConfig(label: "ok", ip: "10.0.0.1"); a.label = String(repeating: "x", count: 41)
        #expect(HelperAdapter(a).label == "Узел")
        a.label = ""; #expect(HelperAdapter(a).label == "Узел")
        a.label = "GrandMA2 (Wine)"; #expect(HelperAdapter(a).label == "GrandMA2 (Wine)")
    }
}
