import Foundation
import SystemConfiguration

/// Сетевые службы macOS для виртуальных адаптеров. Без службы `feth*` существует только на уровне
/// ядра (`ifconfig`), и программы, строящие список адаптеров из SystemConfiguration
/// («Системные настройки», NetLauncher, часть сторонних приложений), его не видят.
public protocol NetworkServiceManager {
    /// Возвращает id созданной службы или nil.
    func create(bsd: String, name: String, ip: String, mask: String) -> String?
    func create(bsd: String, name: String, ip: String, mask: String, id: UUID) -> String?
    /// Удаляет все службы с префиксом `ServiceNaming.prefix`; возвращает их число.
    @discardableResult func removeAll() -> Int
    func remove(ids: [String]) -> Bool
}

public extension NetworkServiceManager {
    func create(bsd: String, name: String, ip: String, mask: String, id: UUID) -> String? {
        create(bsd: bsd, name: name, ip: ip, mask: mask)
    }

    func remove(ids: [String]) -> Bool { removeAll() >= ids.count }
}

public enum ServiceNaming {
    /// Метка наших служб: удаляем только их, чужие настройки сети не трогаем.
    public static let prefix = "VP · "
    public static func name(label: String, iface: String) -> String { "\(prefix)\(label) (\(iface))" }
}

/// Запись в preferences.plist через SCPreferencesPath* (нужны права root, их даёт сторож).
/// Публичный `SCNetworkInterface*` для feth непригоден: SystemConfiguration не знает такие интерфейсы.
public final class SCServiceManager: NetworkServiceManager {
    private let log: (String) -> Void
    private static let prefsFile = "/Library/Preferences/SystemConfiguration/preferences.plist"

    public init(log: @escaping (String) -> Void = { _ in }) { self.log = log }

    /// Один раз сохраняет исходные настройки сети рядом с оригиналом.
    private func backupOnce() {
        let bak = Self.prefsFile + ".virtualpatchcord.bak"
        guard !FileManager.default.fileExists(atPath: bak) else { return }
        try? FileManager.default.copyItem(atPath: Self.prefsFile, toPath: bak)
        log("Резервная копия настроек сети: \(bak)")
    }

    private func open() -> SCPreferences? {
        guard let p = SCPreferencesCreate(nil, "VirtualPatchcord" as CFString, nil) else { return nil }
        guard SCPreferencesLock(p, true) else { return nil }
        return p
    }

    private func currentSet(_ p: SCPreferences) -> String? { SCPreferencesGetValue(p, "CurrentSet" as CFString) as? String }

    private func commit(_ p: SCPreferences) -> Bool {
        SCPreferencesCommitChanges(p) && SCPreferencesApplyChanges(p)
    }

    public func create(bsd: String, name: String, ip: String, mask: String) -> String? {
        create(bsd: bsd, name: name, ip: ip, mask: mask, id: UUID())
    }

    public func create(bsd: String, name: String, ip: String, mask: String, id: UUID) -> String? {
        backupOnce()
        guard let p = open() else { log("Служба \(bsd): не удалось открыть настройки сети"); return nil }
        defer { SCPreferencesUnlock(p) }
        guard let set = currentSet(p) else { log("Служба \(bsd): нет текущего набора сетей"); return nil }
        let sid = id.uuidString
        let service: [String: Any] = [
            "UserDefinedName": name,
            "Interface": ["DeviceName": bsd, "Hardware": "Ethernet", "Type": "Ethernet", "UserDefinedName": name],
            "IPv4": ["ConfigMethod": "Manual", "Addresses": [ip], "SubnetMasks": [mask]],
            "IPv6": ["ConfigMethod": "LinkLocal"],
        ]
        guard SCPreferencesPathSetValue(p, "/NetworkServices/\(sid)" as CFString, service as CFDictionary),
              SCPreferencesPathSetLink(p, "\(set)/Network/Service/\(sid)" as CFString, "/NetworkServices/\(sid)" as CFString)
        else { log("Служба \(bsd): запись не удалась"); return nil }

        let orderPath = "\(set)/Network/Global/IPv4" as CFString
        var global = (SCPreferencesPathGetValue(p, orderPath) as? [String: Any]) ?? [:]
        global["ServiceOrder"] = ((global["ServiceOrder"] as? [String]) ?? []) + [sid]
        _ = SCPreferencesPathSetValue(p, orderPath, global as CFDictionary)

        guard commit(p) else { log("Служба \(bsd): не удалось сохранить (\(SCErrorString(SCError())))"); return nil }
        log("Сетевая служба «\(name)» создана")
        return sid
    }

    @discardableResult
    public func removeAll() -> Int {
        removeMatching { _, service in
            (service["UserDefinedName"] as? String)?.hasPrefix(ServiceNaming.prefix) == true
        } ?? 0
    }

    public func remove(ids: [String]) -> Bool {
        guard !ids.isEmpty else { return true }
        guard ids.allSatisfy({ UUID(uuidString: $0) != nil }) else { return false }
        return removeMatching { id, _ in ids.contains(id) } != nil
    }

    private func removeMatching(_ matches: (String, [String: Any]) -> Bool) -> Int? {
        guard let p = open() else { return nil }
        defer { SCPreferencesUnlock(p) }
        guard let services = SCPreferencesGetValue(p, "NetworkServices" as CFString) as? [String: [String: Any]] else { return nil }
        let ours = services.filter { matches($0.key, $0.value) }.map(\.key)
        guard !ours.isEmpty else { return 0 }
        let sets = (SCPreferencesGetValue(p, "Sets" as CFString) as? [String: Any]) ?? [:]
        for sid in ours {
            for setID in sets.keys {
                let linkPath = "/Sets/\(setID)/Network/Service/\(sid)" as CFString
                if SCPreferencesPathGetLink(p, linkPath) != nil,
                   !SCPreferencesPathRemoveValue(p, linkPath) { return nil }
                let orderPath = "/Sets/\(setID)/Network/Global/IPv4" as CFString
                if var g = SCPreferencesPathGetValue(p, orderPath) as? [String: Any], var o = g["ServiceOrder"] as? [String] {
                    o.removeAll { $0 == sid }; g["ServiceOrder"] = o
                    guard SCPreferencesPathSetValue(p, orderPath, g as CFDictionary) else { return nil }
                }
            }
            guard SCPreferencesPathRemoveValue(p, "/NetworkServices/\(sid)" as CFString) else { return nil }
        }
        if commit(p) { log("Сетевые службы патчкорда удалены: \(ours.count)"); return ours.count }
        log("Не удалось удалить сетевые службы (\(SCErrorString(SCError())))")
        return nil
    }
}
