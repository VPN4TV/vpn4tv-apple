#if os(macOS)
    import Darwin
    import Foundation
    import SystemConfiguration

    /// VPN4TV: another VPN that is on beside ours. Two at once get in each
    /// other's way, and that looks like «connected, but nothing opens». Only
    /// those that want all of the traffic: a network of a company or of friends
    /// that takes only its own addresses disturbs nobody. On the iPhone and the
    /// iPad the system lets only one of them run.
    public enum OtherVPN {
        /// The address of our tunnel in the config (ConfigGenerator): by it ours
        /// is known among the others, whichever of this Mac's programs has
        /// turned it on.
        static let ownAddress = "172.19.0.1"

        /// The others by the names the system settings show, or by that of the
        /// interface when a program has laid its tunnel past the system.
        public static func names() -> [String] {
            let ours = interfaces(with: ownAddress)
            let taking = interfacesTakingAll().filter { isTunnel($0) && !ours.contains($0) }
            guard !taking.isEmpty else { return [] }
            let services = serviceNames()
            return Array(Set(taking.map { services[$0] ?? $0 })).sorted()
        }

        /// What the system gives tunnels; not «ppp», by which some providers let
        /// people into the internet, nor the bridges of virtual machines.
        static func isTunnel(_ interface: String) -> Bool {
            ["utun", "ipsec", "tun", "tap"].contains(String(interface.prefix { !$0.isNumber }))
        }

        /// The interfaces with a way to everywhere over IPv4: 0.0.0.0/0, or its
        /// two halves, by which a VPN goes ahead of the usual one.
        static func interfacesTakingAll() -> Set<String> {
            var request: [Int32] = [CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_DUMP, 0]
            var size = 0
            guard sysctl(&request, UInt32(request.count), nil, &size, nil, 0) == 0, size > 0 else { return [] }
            // The table may grow between the two questions.
            size += size / 4
            var table = [UInt8](repeating: 0, count: size)
            guard sysctl(&request, UInt32(request.count), &table, &size, nil, 0) == 0 else { return [] }
            return interfacesTakingAll(in: Array(table.prefix(size))) { index in
                var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                return if_indextoname(index, &name) == nil ? nil : String(cString: name)
            }
        }

        /// `table`: messages of a header (rt_msghdr) with the addresses its bits
        /// name behind it: the destination, the gateway, the mask, each a
        /// sockaddr rounded up to four bytes. A mask has only the bytes that are
        /// not zero, so that of 0.0.0.0/0 is empty.
        static func interfacesTakingAll(in table: [UInt8], name: (UInt32) -> String?) -> Set<String> {
            let header = MemoryLayout<rt_msghdr>.size
            var found: Set<String> = []
            table.withUnsafeBytes { bytes in
                var start = 0
                while start + header <= bytes.count {
                    let route = bytes.loadUnaligned(fromByteOffset: start, as: rt_msghdr.self)
                    let end = start + Int(route.rtm_msglen)
                    guard end > start, end <= bytes.count else { return }
                    var next = start + header
                    func address(_ bit: Int32) -> Range<Int>? {
                        guard route.rtm_addrs & bit != 0, next < end else { return nil }
                        let length = Int(bytes[next])
                        defer { next += max(4, (length + 3) & ~3) }
                        return next ..< min(next + length, end)
                    }
                    let destination = address(RTA_DST)
                    _ = address(RTA_GATEWAY)
                    let mask = address(RTA_NETMASK)
                    if let destination, route.rtm_flags & RTF_HOST == 0 {
                        // The address itself stands behind the length, the family and the port.
                        let first = destination.count > 4 ? bytes[destination.lowerBound + 4] : 0
                        let length = (mask.map { $0.dropFirst(4) } ?? 0 ..< 0).reduce(0) { $0 + bytes[$1].nonzeroBitCount }
                        if length == 0 || (length == 1 && (first == 0 || first == 128)), let name = name(UInt32(route.rtm_index)) {
                            found.insert(name)
                        }
                    }
                    start = end
                }
            }
            return found
        }

        private static func interfaces(with address: String) -> Set<String> {
            var list: UnsafeMutablePointer<ifaddrs>?
            guard getifaddrs(&list) == 0 else { return [] }
            defer { freeifaddrs(list) }
            var found: Set<String> = []
            var at = list
            while let entry = at?.pointee {
                at = entry.ifa_next
                guard let socket = entry.ifa_addr, socket.pointee.sa_family == UInt8(AF_INET) else { continue }
                var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(socket, socklen_t(socket.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0, String(cString: text) == address {
                    found.insert(String(cString: entry.ifa_name))
                }
            }
            return found
        }

        /// The VPNs of the system settings that are on, by their interface.
        private static func serviceNames() -> [String: String] {
            guard let store = SCDynamicStoreCreate(nil, "vpn4tv" as CFString, nil, nil),
                  let keys = SCDynamicStoreCopyKeyList(store, "State:/Network/Service/[^/]+/IPv4" as CFString) as? [String]
            else { return [:] }
            var names: [String: String] = [:]
            for key in keys {
                let service = key.split(separator: "/").dropFirst(2).first ?? ""
                let state = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any]
                let setup = SCDynamicStoreCopyValue(store, "Setup:/Network/Service/\(service)" as CFString) as? [String: Any]
                if let interface = state?["InterfaceName"] as? String, let name = setup?["UserDefinedName"] as? String, !name.isEmpty {
                    names[interface] = name
                }
            }
            return names
        }
    }
#endif
