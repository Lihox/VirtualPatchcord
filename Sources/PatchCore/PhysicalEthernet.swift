import Foundation
import SystemConfiguration
import IOKit

/// Идентификатор записи IORegistry действует только до отключения устройства.
public struct PhysicalEthernet: Codable, Equatable, Identifiable {
    public var id: UInt64 { registryID }
    public let name: String
    public let bsdName: String
    public let registryID: UInt64

    public init(name: String, bsdName: String, registryID: UInt64) {
        self.name = name; self.bsdName = bsdName; self.registryID = registryID
    }

    public enum Link: String { case active, inactive, unknown }

    /// Вывод ifconfig используется только для отображения состояния и MTU.
    public func status(runner: CommandRunner = SystemRunner()) -> (link: Link, mtu: Int?) {
        let result = runner.run([Cmd.ifconfig, bsdName])
        guard result.status == 0 else { return (.unknown, nil) }
        let lines = result.out.components(separatedBy: .newlines)
        let link: Link = lines.contains(where: { $0.trimmingCharacters(in: .whitespaces) == "status: active" }) ? .active :
            lines.contains(where: { $0.trimmingCharacters(in: .whitespaces) == "status: inactive" }) ? .inactive : .unknown
        let words = (lines.first ?? "").split(whereSeparator: { $0.isWhitespace })
        let mtu = words.firstIndex(of: "mtu").flatMap { $0 + 1 < words.count ? Int(words[$0 + 1]) : nil }
        return (link, mtu)
    }

    /// Повторная проверка выполняется в helper непосредственно перед включением в мост.
    public static func rejection(selected: PhysicalEthernet, requiredMTUs: [Int]) -> String? {
        let current = discover().first { $0.bsdName == selected.bsdName && $0.registryID == selected.registryID }
        guard let current else { return "Устройство исчезло или изменилось" }
        let runner = SystemRunner()
        let bsd = current.bsdName
        let details = runner.run([Cmd.ifconfig, bsd])
        let hasIP: Bool? = details.status == 0 ? details.out.split(separator: "\n").contains {
            let fields = $0.split(whereSeparator: \.isWhitespace)
            return fields.first == "inet" || fields.first == "inet6"
        } : nil

        let tables = ["inet", "inet6"].map { runner.run(["/usr/sbin/netstat", "-rn", "-f", $0]) }
        let hasRoute: Bool? = tables.allSatisfy { $0.status == 0 && $0.out.contains("Netif") } ? tables.contains { table in
            table.out.split(separator: "\n").contains { line in
                line.split(whereSeparator: \.isWhitespace).contains(Substring(bsd))
            }
        } : nil

        let preferences = SCPreferencesCreate(nil, "Virtual Patchcord" as CFString, nil)
        let services = preferences.flatMap { SCNetworkServiceCopyAll($0) as? [SCNetworkService] }
        let hasService = services?.contains { service in
            guard let interface = SCNetworkServiceGetInterface(service) else { return false }
            return deviceName(interface) == bsd
        }
        let ipSummary = runner.run(["/usr/sbin/ipconfig", "getsummary", bsd])
        // IPConfiguration reports this specific message for a kernel interface it does not manage.
        let unmanaged = details.status == 0 && ipSummary.status != 0 &&
            ipSummary.out.trimmingCharacters(in: .whitespacesAndNewlines) ==
                "ipconfig_get_summary(\(bsd)) failed: interface doesn't exist"

        let allInterfaces = runner.run([Cmd.ifconfig, "-a"])
        let kernelMembership: Bool? = allInterfaces.status == 0 && allInterfaces.out.contains("\(bsd): flags=")
            ? allInterfaces.out.split(separator: "\n").contains { line in
                let words = line.split(whereSeparator: \.isWhitespace)
                guard words.contains(Substring(bsd)), let first = words.first else { return false }
                return ["member:", "bond", "vlan:", "parent"].contains(first)
            } : nil
        let vlanParents = preferences.flatMap { SCVLANInterfaceCopyAll($0) as? [SCVLANInterface] }?.map {
            SCVLANInterfaceGetPhysicalInterface($0).flatMap(deviceName)
        }
        let bonds = preferences.flatMap { SCBondInterfaceCopyAll($0) as? [SCBondInterface] }
        let bondMembers = bonds?.map { SCBondInterfaceGetMemberInterfaces($0) as? [SCNetworkInterface] }
        let configuredMembership: Bool?
        if let vlanParents, let bondMembers, vlanParents.allSatisfy({ $0 != nil }), bondMembers.allSatisfy({ $0 != nil }) {
            configuredMembership = vlanParents.contains(bsd) || bondMembers.compactMap { $0 }.joined().contains {
                deviceName($0) == bsd
            }
        } else {
            configuredMembership = nil
        }
        let membership: Bool? = kernelMembership == true || configuredMembership == true ? true :
            kernelMembership == false && configuredMembership == false ? false : nil

        let evidence = EthernetEvidence(device: current, isDedicatedWiredHardware: hasPhysicalProvider(current),
                                        hasIPConfiguration: hasIP == true || hasService == true ? true :
                                            hasIP == false && hasService == false ? false : nil,
                                        hasDHCP: unmanaged ? false : nil, hasRoute: hasRoute,
                                        hasForeignMembership: membership, mtu: current.status().mtu)
        return evidence.rejection(selected: selected, requiredMTUs: requiredMTUs)
    }

    private static func deviceName(_ interface: SCNetworkInterface) -> String? {
        SCNetworkInterfaceGetBSDName(interface) as String?
    }

    private static func hasPhysicalProvider(_ device: PhysicalEthernet) -> Bool {
        guard let matching = IOBSDNameMatching(kIOMainPortDefault, 0, device.bsdName) else { return false }
        let interface = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard interface != 0 else { return false }
        defer { IOObjectRelease(interface) }
        var registryID: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(interface, &registryID) == KERN_SUCCESS,
              registryID == device.registryID else { return false }

        var iterator: io_iterator_t = 0
        guard IORegistryEntryCreateIterator(interface, kIOServicePlane,
                                           IOOptionBits(kIORegistryIterateParents | kIORegistryIterateRecursively),
                                           &iterator) == KERN_SUCCESS else { return false }
        defer { IOObjectRelease(iterator) }
        var hardware = false
        while case let provider = IOIteratorNext(iterator), provider != 0 {
            defer { IOObjectRelease(provider) }
            if IOObjectConformsTo(provider, "AppleThunderboltIPPort") != 0 ||
                IOObjectConformsTo(provider, "IOUSBDeviceInterface") != 0 { return false }
            if IOObjectConformsTo(provider, "IOUSBHostDevice") != 0 ||
                IOObjectConformsTo(provider, "IOPCIDevice") != 0 ||
                IOObjectConformsTo(provider, "AppleARMIODevice") != 0 { hardware = true }
        }
        return hardware && IOIteratorIsValid(iterator) != 0
    }

    /// Только чтение системного списка. Наличие в списке не означает допуск к мосту.
    public static func discover() -> [PhysicalEthernet] {
        guard let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else { return [] }
        return interfaces.compactMap { interface in
            guard let type = SCNetworkInterfaceGetInterfaceType(interface) as String?,
                  type == (kSCNetworkInterfaceTypeEthernet as String),
                  let bsd = SCNetworkInterfaceGetBSDName(interface) as String?,
                  let matching = IOBSDNameMatching(kIOMainPortDefault, 0, bsd) else { return nil }
            let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
            guard service != 0 else { return nil }
            defer { IOObjectRelease(service) }
            guard IOObjectConformsTo(service, "IOEthernetInterface") != 0 else { return nil }
            var registryID: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(service, &registryID) == KERN_SUCCESS, registryID != 0 else { return nil }
            return PhysicalEthernet(name: (SCNetworkInterfaceGetLocalizedDisplayName(interface) as String?) ?? bsd,
                                    bsdName: bsd, registryID: registryID)
        }.sorted { $0.bsdName.localizedStandardCompare($1.bsdName) == .orderedAscending }
    }
}

/// Все факты должны быть получены заново непосредственно перед привязкой в helper.
/// nil означает, что состояние не удалось надёжно определить.
public struct EthernetEvidence {
    public var device: PhysicalEthernet?
    public var isDedicatedWiredHardware: Bool?
    public var hasIPConfiguration: Bool?
    public var hasDHCP: Bool?
    public var hasRoute: Bool?
    public var hasForeignMembership: Bool?
    public var mtu: Int?

    public init(device: PhysicalEthernet?, isDedicatedWiredHardware: Bool?, hasIPConfiguration: Bool?,
                hasDHCP: Bool?, hasRoute: Bool?, hasForeignMembership: Bool?, mtu: Int?) {
        self.device = device; self.isDedicatedWiredHardware = isDedicatedWiredHardware
        self.hasIPConfiguration = hasIPConfiguration; self.hasDHCP = hasDHCP
        self.hasRoute = hasRoute; self.hasForeignMembership = hasForeignMembership; self.mtu = mtu
    }

    public func rejection(selected: PhysicalEthernet, requiredMTUs: [Int]) -> String? {
        guard let device, device.bsdName == selected.bsdName, device.registryID == selected.registryID else { return "Устройство исчезло или изменилось" }
        if hasIPConfiguration == true { return "На порту обнаружен IP-адрес" }
        if hasRoute == true { return "Порт используется маршрутом" }
        if hasForeignMembership == true { return "Порт уже входит в другой мост" }
        guard isDedicatedWiredHardware == true else { return "Не подтверждён выделенный проводной Ethernet" }
        guard hasIPConfiguration == false else { return "IP-конфигурация занята или неизвестна" }
        guard hasDHCP == false else { return "Состояние DHCP занято или неизвестно" }
        guard hasRoute == false else { return "Маршруты заняты или неизвестны" }
        guard hasForeignMembership == false else { return "Принадлежность другому мосту, VLAN или агрегации занята или неизвестна" }
        guard let mtu, !requiredMTUs.isEmpty, requiredMTUs.allSatisfy({ $0 == mtu }) else { return "MTU несовместим или неизвестен" }
        return nil
    }
}
