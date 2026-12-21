import Testing
@testable import PatchCore

private struct EthernetStatusRunner: CommandRunner {
    let output: String
    let status: Int32
    func run(_ argv: [String]) -> (status: Int32, out: String) { (status, output) }
}

@Suite struct PhysicalEthernetTests {
    let device = PhysicalEthernet(name: "USB Ethernet", bsdName: "en7", registryID: 42)

    func safe() -> EthernetEvidence {
        EthernetEvidence(device: device, isDedicatedWiredHardware: true, hasIPConfiguration: false,
                         hasDHCP: false, hasRoute: false, hasForeignMembership: false, mtu: 1500)
    }

    @Test func rejectsUnknownAndBusyStates() {
        #expect(safe().rejection(selected: device, requiredMTUs: [1500, 1500]) == nil)
        var e = safe(); e.hasRoute = nil
        #expect(e.rejection(selected: device, requiredMTUs: [1500]) != nil)
        e = safe(); e.hasDHCP = true
        #expect(e.rejection(selected: device, requiredMTUs: [1500]) != nil)
        e = safe(); e.hasForeignMembership = true
        #expect(e.rejection(selected: device, requiredMTUs: [1500]) != nil)
        e = safe(); e.isDedicatedWiredHardware = nil
        #expect(e.rejection(selected: device, requiredMTUs: [1500]) != nil)
        #expect(safe().rejection(selected: device, requiredMTUs: [9000]) != nil)
    }

    @Test func parsesCableStatusAndMTU() {
        let active = device.status(runner: EthernetStatusRunner(output: "en7: flags=8863 mtu 1500\n\tstatus: active\n", status: 0))
        #expect(active.link == .active && active.mtu == 1500)
        let unknown = device.status(runner: EthernetStatusRunner(output: "permission denied", status: 1))
        #expect(unknown.link == .unknown && unknown.mtu == nil)
    }

    @Test func rejectsReusedBSDName() {
        var e = safe(); e.device = PhysicalEthernet(name: "USB Ethernet", bsdName: "en7", registryID: 43)
        #expect(e.rejection(selected: device, requiredMTUs: [1500]) != nil)
    }
}
