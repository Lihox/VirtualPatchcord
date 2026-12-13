import Foundation

public struct IfStats: Equatable {
    public var running: Bool
    public var rxPackets: UInt64, txPackets: UInt64
    public var rxBytes: UInt64, txBytes: UInt64
}

public enum InterfaceMonitor {
    /// Статистика всех интерфейсов через getifaddrs (без запуска процессов).
    // shortcut: счётчики if_data 32-битные и переполняются на ~4 ГБ; перейти на sysctl if_data64 при необходимости.
    public static func read() -> [String: IfStats] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [:] }
        defer { freeifaddrs(head) }
        var out = [String: IfStats]()
        var p: UnsafeMutablePointer<ifaddrs>? = first
        let want = UInt32(IFF_UP | IFF_RUNNING)
        while let cur = p {
            let ifa = cur.pointee
            if let addr = ifa.ifa_addr, Int32(addr.pointee.sa_family) == AF_LINK, let data = ifa.ifa_data {
                let d = data.assumingMemoryBound(to: if_data.self).pointee
                out[String(cString: ifa.ifa_name)] = IfStats(
                    running: ifa.ifa_flags & want == want,
                    rxPackets: UInt64(d.ifi_ipackets), txPackets: UInt64(d.ifi_opackets),
                    rxBytes: UInt64(d.ifi_ibytes), txBytes: UInt64(d.ifi_obytes))
            }
            p = ifa.ifa_next
        }
        return out
    }
}
