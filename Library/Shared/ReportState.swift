import Foundation
import Network
#if canImport(Darwin)
    import Darwin
#endif

/// VPN4TV: the device and the app at the moment of a report to support, a line each: the clock, the settings, the
/// networks, the last key downloads. The same lines as in the reports of Android and of our desktop programs, which
/// support and its assistant read alike. No addresses: they can name the person.
public enum ReportState {
    private static let launched = Date()

    /// To be called at the app's start: the report says how long it has run.
    public static func begin() { _ = launched }

    public static func lines(tunnel: String) async -> [String] {
        let now = Date()
        var lines = [
            "now: \(clock(now)) UTC, on the device \(clock(now, .current)) (\(offset(now)))",
            "up: the device for \(span(ProcessInfo.processInfo.systemUptime)), the app for \(span(now.timeIntervalSince(launched)))",
            "vpn: \(tunnel)",
        ]
        lines.append(await settings())
        lines.append("network: " + describe(await path()))
        lines.append(interfacesUp())
        return lines + KeyNotes.lines(KeyNotes.store)
    }

    private static func settings() async -> String {
        let fakeDns = await SharedPreferences.fakeDnsEnabled.get(), fakeDnsOff = await SharedPreferences.fakeDnsAutoDisabled.get()
        let onDemand = await SharedPreferences.onDemandEnabled.get(), always = await SharedPreferences.alwaysOn.get()
        var text = "settings: fakeDns=\(fakeDns)\(fakeDns && fakeDnsOff ? "(off for the session)" : "")"
        text += " allThroughVpn=\(await SharedPreferences.allThroughVpn.get()) bypassLan=\(await SharedPreferences.bypassLan.get())"
        #if os(macOS)
            let mode = await SharedPreferences.perAppMode.get()
            text += " perApp=\(mode == PerApp.Mode.off.rawValue ? "off" : "\(mode)(\(await SharedPreferences.perAppBundles.get().count))")"
        #endif
        text += " connects=\(always ? "always" : onDemand ? "by rules" : "by hand")"
        return text
    }

    // MARK: - the networks

    /// The path the system gives this process; nil when it does not say within a second.
    static func path() async -> Network.NWPath? {
        let monitor = NWPathMonitor()
        let paths = AsyncStream<Network.NWPath> { continuation in
            monitor.pathUpdateHandler = { continuation.yield($0) }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: .global(qos: .userInitiated))
        }
        return await withTaskGroup(of: Network.NWPath?.self) { group in
            group.addTask { for await path in paths { return path }; return nil }
            group.addTask { try? await Task.sleep(nanoseconds: NSEC_PER_SEC); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// «wifi en0, routes v4+v6, metered; also cellular pdp_ip0».
    public static func describe(_ path: Network.NWPath?) -> String {
        guard let path else { return "not told in time" }
        guard path.status != .unsatisfied else { return "none" }
        func name(_ interface: NWInterface) -> String {
            let kind = switch interface.type {
            case .wifi: "wifi"
            case .cellular: "cellular"
            case .wiredEthernet: "ethernet"
            case .loopback: "loopback"
            default: "other"
            }
            return "\(kind) \(interface.name)"
        }
        var text = path.availableInterfaces.first.map(name) ?? "no interface"
        text += path.supportsIPv4 && path.supportsIPv6 ? ", routes v4+v6" : path.supportsIPv4 ? ", routes v4" : path.supportsIPv6 ? ", routes v6 only" : ", no default route"
        if !path.supportsDNS { text += ", no dns" }
        if path.isExpensive { text += ", metered" }
        if path.isConstrained { text += ", low data mode" }
        if path.status == .requiresConnection { text += ", not connected yet" }
        let others = path.availableInterfaces.dropFirst().map(name)
        return text + (others.isEmpty ? "" : "; also " + others.joined(separator: ", "))
    }

    /// The interfaces that are up with an address, by name and family: a second utun is another VPN.
    static func interfacesUp() -> String {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return "interfaces up: not read" }
        defer { freeifaddrs(first) }
        var order: [String] = []
        var families: [String: Set<String>] = [:]
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(entry.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, let address = entry.pointee.ifa_addr else { continue }
            let family: String
            switch Int32(address.pointee.sa_family) {
            case AF_INET: family = "IPv4"
            case AF_INET6:
                // Every interface has a link-local one; it goes nowhere.
                let local = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr.__u6_addr.__u6_addr8.0 == 0xFE && $0.pointee.sin6_addr.__u6_addr.__u6_addr8.1 & 0xC0 == 0x80 }
                if local { continue }
                family = "IPv6"
            default: continue
            }
            let name = String(cString: entry.pointee.ifa_name)
            if families[name] == nil { order.append(name) }
            families[name, default: []].insert(family)
        }
        return "interfaces up: " + (order.isEmpty ? "none" : order.map { "\($0) (\((families[$0] ?? []).sorted().joined(separator: ", ")))" }.joined(separator: ", "))
    }

    // MARK: - the times

    static func clock(_ date: Date, _ zone: TimeZone = TimeZone(identifier: "UTC")!) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.month, .day, .hour, .minute, .second], from: date)
        return String(format: "%02d-%02d %02d:%02d:%02d", parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
    }

    private static func offset(_ date: Date) -> String {
        let minutes = TimeZone.current.secondsFromGMT(for: date) / 60
        return String(format: "UTC%@%02d:%02d", minutes < 0 ? "-" : "+", abs(minutes) / 60, abs(minutes) % 60)
    }

    static func span(_ seconds: TimeInterval) -> String {
        let minutes = Int(max(0, seconds) / 60)
        return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
    }
}
