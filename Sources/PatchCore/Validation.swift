import Foundation

/// Строгая проверка всех полей. Тот же код выполняется и в GUI, и в root-helper'е:
/// в `ifconfig` попадают только значения, прошедшие эти функции.
public enum Validation {
    public static let mtuRange = 576...9000

    public static func parseIPv4(_ s: String) -> UInt32? {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var v: UInt32 = 0
        for p in parts {
            guard (1...3).contains(p.count), p.allSatisfy({ ("0"..."9").contains($0) }),
                  let n = UInt32(p), n <= 255 else { return nil }
            if p.count > 1 && p.first == "0" { return nil }   // без восьмеричной неоднозначности
            v = v << 8 | n
        }
        return v
    }

    public static func format(_ v: UInt32) -> String {
        "\(v >> 24).\((v >> 16) & 255).\((v >> 8) & 255).\(v & 255)"
    }

    /// Принимает `255.0.0.0`, `/8` или `8`; возвращает маску в точечной записи.
    public static func normalizeMask(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        var m: UInt32
        if s.contains(".") {
            guard let v = parseIPv4(s) else { return nil }
            m = v
        } else {
            let digits = s.hasPrefix("/") ? String(s.dropFirst()) : s
            guard digits.allSatisfy({ ("0"..."9").contains($0) }), let p = Int(digits), (1...30).contains(p)
            else { return nil }
            m = ~UInt32(0) << UInt32(32 - p)
        }
        let inv = ~m
        guard m != 0, inv & (inv &+ 1) == 0, inv >= 3 else { return nil }   // смежная, не длиннее /30
        return format(m)
    }

    public static func broadcast(ip: String, mask: String) -> String? {
        guard let i = parseIPv4(ip), let m = normalizeMask(mask).flatMap(parseIPv4) else { return nil }
        return format(i | ~m)
    }

    /// nil — адрес годен; иначе текст ошибки для UI.
    public static func addressError(ip: String, mask: String) -> String? {
        guard let v = parseIPv4(ip) else { return "Некорректный IPv4-адрес" }
        if v == 0 { return "Адрес 0.0.0.0 недопустим" }
        if v == .max { return "Адрес 255.255.255.255 недопустим" }
        if v >> 24 == 127 { return "Адреса 127.x зарезервированы за loopback" }
        if v >> 24 >= 224 { return "Multicast/зарезервированный адрес нельзя назначить адаптеру" }
        if let m = normalizeMask(mask).flatMap(parseIPv4) {
            if v & ~m == 0 { return "Это адрес сети, а не узла" }
            if v & ~m == ~m { return "Это широковещательный адрес подсети" }
        }
        return nil
    }

    public static func maskError(_ mask: String) -> String? {
        normalizeMask(mask) == nil ? "Маска: смежная, формата 255.0.0.0 или /8 (до /30)" : nil
    }

    public static func broadcastError(_ b: String, ip: String, mask: String) -> String? {
        guard let bv = parseIPv4(b) else { return "Некорректный broadcast" }
        guard let i = parseIPv4(ip), let m = normalizeMask(mask).flatMap(parseIPv4) else { return nil }
        if bv & m != i & m { return "Broadcast вне подсети адаптера" }
        if bv == i { return "Broadcast совпадает с адресом узла" }
        return nil
    }

    public static func mtuError(_ mtu: Int) -> String? {
        mtuRange.contains(mtu) ? nil : "MTU: \(mtuRange.lowerBound)…\(mtuRange.upperBound)"
    }

    /// Пустая строка — системный автоматический MAC.
    public static func macError(_ mac: String) -> String? {
        if mac.isEmpty { return nil }
        guard mac.range(of: "^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}$", options: .regularExpression) != nil
        else { return "MAC: формат 02:xx:xx:xx:xx:xx" }
        let first = UInt8(mac.prefix(2), radix: 16) ?? 1
        if first & 1 == 1 { return "MAC не должен быть multicast" }
        if mac.lowercased() == "00:00:00:00:00:00" { return "Нулевой MAC недопустим" }
        return nil
    }

    /// Локально администрируемый unicast MAC (`02:xx:xx:xx:xx:xx`).
    public static func randomMAC() -> String {
        let b = (0..<5).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }
        return (["02"] + b).joined(separator: ":")
    }

    public static func labelError(_ s: String) -> String? {
        if s.count > 40 { return "Метка длиннее 40 символов" }
        if s.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) { return "Метка содержит управляющие символы" }
        return nil
    }

    public static func incrementIP(_ ip: String) -> String? {
        guard let v = parseIPv4(ip) else { return nil }
        let n = v &+ 1
        return (n & 255 == 0 || n & 255 == 255) ? nil : format(n)
    }

    /// Ошибки по каждому адаптеру профиля, включая дубли IP и MAC внутри профиля.
    public static func issues(_ p: Profile) -> [UUID: [String]] {
        var out = [UUID: [String]]()
        var ipSeen = [UInt32: Int](), macSeen = [String: Int]()
        for a in p.adapters {
            if let v = parseIPv4(a.ip) { ipSeen[v, default: 0] += 1 }
            if !a.mac.isEmpty { macSeen[a.mac.lowercased(), default: 0] += 1 }
        }
        for a in p.adapters {
            var e = [String]()
            if let x = labelError(a.label) { e.append(x) }
            if let x = addressError(ip: a.ip, mask: a.mask) { e.append(x) }
            if let x = maskError(a.mask) { e.append(x) }
            if a.manualBroadcast, let x = broadcastError(a.broadcast, ip: a.ip, mask: a.mask) { e.append(x) }
            if let x = mtuError(a.mtu) { e.append(x) }
            if let x = macError(a.mac) { e.append(x) }
            if let v = parseIPv4(a.ip), ipSeen[v, default: 0] > 1 { e.append("Дублирующийся IP в профиле") }
            if !a.mac.isEmpty, macSeen[a.mac.lowercased(), default: 0] > 1 { e.append("Дублирующийся MAC в профиле") }
            if !e.isEmpty { out[a.id] = e }
        }
        return out
    }
}
