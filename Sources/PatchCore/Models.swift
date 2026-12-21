import Foundation

public struct AdapterConfig: Codable, Equatable, Identifiable {
    public var id: UUID
    public var label: String
    public var ip: String
    public var mask: String
    public var broadcast: String
    public var manualBroadcast: Bool
    public var mtu: Int
    public var mac: String

    public init(id: UUID = UUID(), label: String, ip: String, mask: String = "255.0.0.0",
                broadcast: String = "", manualBroadcast: Bool = false, mtu: Int = 1500, mac: String = "") {
        self.id = id; self.label = label; self.ip = ip; self.mask = mask
        self.broadcast = broadcast; self.manualBroadcast = manualBroadcast; self.mtu = mtu; self.mac = mac
    }

    public var effectiveBroadcast: String {
        manualBroadcast ? broadcast : (Validation.broadcast(ip: ip, mask: mask) ?? "")
    }
}

public struct Profile: Codable, Equatable, Identifiable {
    public static let minAdapters = 2
    public static let maxAdapters = 5

    public var id: UUID
    public var name: String
    public var adapters: [AdapterConfig]
    /// Маршрут sACN-мультикаста 239.255.0.0/16 на адаптер №1 на время сессии.
    public var bindMulticastToFirst: Bool
    // nil сохраняет совместимость с профилями 1.0.0. Сам порт в JSON не хранится.
    public var physicalEthernetEnabled: Bool?

    public init(id: UUID = UUID(), name: String, adapters: [AdapterConfig], bindMulticastToFirst: Bool = false) {
        self.id = id; self.name = name; self.adapters = adapters; self.bindMulticastToFirst = bindMulticastToFirst
    }

    /// Меняет число адаптеров (2…5); новые получают следующий свободный IP.
    public mutating func setCount(_ n: Int) {
        let n = min(max(n, Self.minAdapters), Self.maxAdapters)
        while adapters.count > n { adapters.removeLast() }
        while adapters.count < n {
            let last = adapters.last
            adapters.append(AdapterConfig(
                label: "Узел \(adapters.count + 1)",
                ip: Validation.incrementIP(last?.ip ?? "10.0.0.0") ?? "10.0.0.1",
                mask: last?.mask ?? "255.0.0.0", mtu: last?.mtu ?? 1500))
        }
    }

    /// «Автозаполнение по порядку»: адаптеры после `index` получают следующие IP и ту же маску.
    public mutating func autofillIPs(after index: Int) {
        guard adapters.indices.contains(index) else { return }
        for j in (index + 1)..<max(adapters.count, index + 1) {
            if let ip = Validation.incrementIP(adapters[j - 1].ip) { adapters[j].ip = ip }
            adapters[j].mask = adapters[index].mask
        }
    }

    /// Копия с новыми id — для дублирования и импорта.
    public func copy(named newName: String) -> Profile {
        var p = self
        p.id = UUID(); p.name = newName
        p.physicalEthernetEnabled = nil
        p.adapters = adapters.map { var a = $0; a.id = UUID(); return a }
        return p
    }

    public static var presets: [Profile] {
        [
            Profile(name: "GrandMA2 ↔ Capture (Art-Net 2.x)", adapters: [
                AdapterConfig(label: "GrandMA2 (Wine)", ip: "2.0.0.1", broadcast: "2.255.255.255"),
                AdapterConfig(label: "Capture 2023", ip: "2.0.0.2", broadcast: "2.255.255.255"),
            ]),
            Profile(name: "Световая сеть (Art-Net 10.x, 3 узла)", adapters: [
                AdapterConfig(label: "Пульт", ip: "10.0.0.1"),
                AdapterConfig(label: "Capture", ip: "10.0.0.2"),
                AdapterConfig(label: "Монитор", ip: "10.0.0.3"),
            ]),
            Profile(name: "Мультикаст стенд (sACN 192.168.100.x, 4 узла)", adapters: (1...4).map {
                AdapterConfig(label: ["Пульт", "Визуализатор", "Медиасервер", "Монитор"][$0 - 1],
                              ip: "192.168.100.\($0)", mask: "255.255.255.0")
            }, bindMulticastToFirst: true),
        ]
    }
}
