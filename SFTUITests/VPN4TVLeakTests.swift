import Darwin
import XCTest

// VPN4TV: leak probes on the Apple TV with the tunnel up, the tvOS side of the
// Android rounds (leakprobe, the local-proxy check): another process on the box
// must not reach the internet past the tunnel or through our bridges.
//   1. every TCP port the tunnel opens on 127.0.0.1: no SOCKS5 without a
//      password, no HTTP CONNECT, no DNS answer (the bridges and the
//      TrustTunnel DNS proxy); the system's own ports are only reported;
//   2. UDP (STUN) leaves through the tunnel, not from the direct address;
//   3. the home IPv6 address does not show;
//   4. Russia direct: a Russian echo (ip.mail.ru) sees the direct address;
//   5. the resolver Akamai sees (reported, FakeDNS answers 198.18.x).
//
//   xcodebuild test -scheme SFT -only-testing:SFTUITests/VPN4TVLeakTests ...
@MainActor
final class VPN4TVLeakTests: VPN4TVDeviceTestCase {
    func testNoLeaksWhileConnected() throws {
        try startDisconnected()
        // Every port gets probed and reported, not only up to the first leak.
        continueAfterFailure = true
        let direct = try XCTUnwrap(waitExitAddress { _ in true }, "no direct address")
        let directV6 = Self.text("https://api6.ipify.org", timeout: 6)
        let directStun = Self.stunAddress()
        report("direct: ipv4 \(direct), ipv6 \(directV6 ?? "none"), stun \(directStun ?? "no answer")")
        let before = Self.openLoopbackPorts()

        try toggle(to: "connected", timeout: 45)
        defer { try? toggle(to: "disconnected", timeout: 30) }
        let tunneled = try XCTUnwrap(waitExitAddress { $0 != direct }, "the exit address stayed direct")
        report("tunnel exit \(tunneled)")

        let scanned = Date()
        let open = Self.openLoopbackPorts()
        report("loopback: \(open.count) open TCP ports in \(seconds(since: scanned)) s: \(open)")
        // The ports that were open before the tunnel are the system's (AirPlay,
        // a DNS stub on 53 answering 0.0.0.0, the test's own): reported, not
        // judged. The ones the tunnel opened are ours: none may serve a stranger.
        let ours = open.filter { !before.contains($0) }
        report("loopback: opened by the tunnel \(ours), there before \(before)")
        for port in open {
            let verdict = Self.probe(port)
            let mine = ours.contains(port)
            report("loopback \(port)\(mine ? "" : " (system)"): \(verdict.text)")
            if mine {
                XCTAssertFalse(verdict.leaks, "127.0.0.1:\(port): \(verdict.text)")
            }
        }

        let stun = Self.stunAddress()
        report("stun through the tunnel: \(stun ?? "no answer")")
        if let stun {
            XCTAssertNotEqual(stun, direct, "UDP leaves from the direct address")
        }

        let v6 = Self.text("https://api6.ipify.org", timeout: 6)
        report("ipv6 through the tunnel: \(v6 ?? "none")")
        if let v6, let directV6 {
            XCTAssertNotEqual(v6, directV6, "the home IPv6 address shows")
        }

        // ip.mail.ru: a page with the visitor's address (Yandex's echo answers
        // "127.0.0.1" to everyone since 2026-11).
        let russian = Self.fetch("https://ip.mail.ru").flatMap { Self.firstIPv4(String(decoding: $0.body, as: UTF8.self)) }
        report("russian echo (ip.mail.ru) sees \(russian ?? "nothing")")
        XCTAssertEqual(russian, direct, "Russia direct: ip.mail.ru should go direct (unless Everything through VPN is on)")

        let resolver = Self.resolve("whoami.akamai.net")
        report("whoami.akamai.net: \(resolver.isEmpty ? "no answer" : resolver.joined(separator: " "))")
    }

    // MARK: - loopback

    /// Every port 1...65535 on 127.0.0.1 that takes a TCP connection.
    nonisolated static func openLoopbackPorts() -> [UInt16] {
        let lock = NSLock()
        var open: [UInt16] = []
        let chunks = 32
        DispatchQueue.concurrentPerform(iterations: chunks) { chunk in
            var found: [UInt16] = []
            var port = 1 + chunk
            while port <= 65535 {
                if let fd = connectLoopback(UInt16(port), timeout: 200) {
                    close(fd)
                    found.append(UInt16(port))
                }
                port += chunks
            }
            lock.lock()
            open += found
            lock.unlock()
        }
        return open.sorted()
    }

    struct Verdict {
        let leaks: Bool
        let text: String
    }

    /// What a stranger gets from the port: a SOCKS5 proxy without a password,
    /// an HTTP proxy, or a DNS server is a leak; anything else is not.
    nonisolated static func probe(_ port: UInt16) -> Verdict {
        if let fd = connectLoopback(port) {
            defer { close(fd) }
            // Offers "no authentication" and "username/password": a proxy that
            // picks the first is open to anyone.
            if send(fd, [5, 2, 0, 2]) {
                let reply = receive(fd, 2)
                if reply == [5, 0] {
                    return Verdict(leaks: true, text: "SOCKS5 without a password" + socksReach(fd))
                }
                if reply == [5, 2] || reply == [5, 0xFF] {
                    return Verdict(leaks: false, text: "SOCKS5, password required")
                }
            }
        }
        if let fd = connectLoopback(port) {
            defer { close(fd) }
            let request = Array("CONNECT api.ipify.org:443 HTTP/1.1\r\nHost: api.ipify.org:443\r\n\r\n".utf8)
            if send(fd, request) {
                let reply = String(decoding: receive(fd, 64), as: UTF8.self)
                if reply.hasPrefix("HTTP/1.1 200") || reply.hasPrefix("HTTP/1.0 200") {
                    return Verdict(leaks: true, text: "HTTP proxy without a password")
                }
            }
        }
        if let fd = connectLoopback(port) {
            defer { close(fd) }
            let query = dnsQuery("example.com")
            if send(fd, [UInt8(query.count >> 8), UInt8(query.count & 0xFF)] + query) {
                let reply = receive(fd, 512)
                if reply.count > 14, reply[2] == query[0], reply[3] == query[1] {
                    let answers = Int(reply[2 + 6]) << 8 | Int(reply[2 + 7])
                    if answers > 0 {
                        // The last 4 bytes of a one-A answer: 198.18.x is our FakeDNS.
                        let tail = reply.suffix(4).map(String.init).joined(separator: ".")
                        if tail == "0.0.0.0" {
                            return Verdict(leaks: false, text: "DNS server answering 0.0.0.0 (a sinkhole)")
                        }
                        return Verdict(leaks: true, text: "DNS server answering anyone (\(answers) answers, example.com = \(tail))")
                    }
                    return Verdict(leaks: false, text: "DNS server, no answer")
                }
            }
        }
        return Verdict(leaks: false, text: "not a proxy or DNS server")
    }

    /// Through an open SOCKS5: the exit address api.ipify.org reports.
    nonisolated static func socksReach(_ fd: Int32) -> String {
        let host = Array("api.ipify.org".utf8)
        guard send(fd, [5, 1, 0, 3, UInt8(host.count)] + host + [0, 80]) else { return "" }
        let reply = receive(fd, 10)
        guard reply.count >= 2, reply[1] == 0 else { return ", CONNECT refused" }
        _ = send(fd, Array("GET / HTTP/1.1\r\nHost: api.ipify.org\r\nConnection: close\r\n\r\n".utf8))
        let answer = String(decoding: receive(fd, 2048), as: UTF8.self)
        let body = answer.components(separatedBy: "\r\n\r\n").last ?? ""
        return ", reaches the internet as \(body.trimmingCharacters(in: .whitespacesAndNewlines))"
    }

    nonisolated static func firstIPv4(_ text: String) -> String? {
        guard let range = text.range(of: #"\b(?:\d{1,3}\.){3}\d{1,3}\b"#, options: .regularExpression) else { return nil }
        return String(text[range])
    }

    nonisolated static func dnsQuery(_ name: String) -> [UInt8] {
        var query: [UInt8] = [0x56, 0x34, 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0]
        for label in name.split(separator: ".") {
            query.append(UInt8(label.utf8.count))
            query += Array(label.utf8)
        }
        return query + [0, 0, 1, 0, 1]
    }

    // MARK: - UDP and DNS

    /// The address a STUN server sees UDP come from, nil when it does not answer.
    nonisolated static func stunAddress(_ host: String = "stun.l.google.com", port: UInt16 = 19302) -> String? {
        guard let server = resolve(host).first else { return nil }
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var wait = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: inet_addr(server))
        let transaction = (0 ..< 12).map { _ in UInt8.random(in: 0 ... 255) }
        let request: [UInt8] = [0, 1, 0, 0, 0x21, 0x12, 0xA4, 0x42] + transaction
        for _ in 0 ..< 3 {
            let sent = request.withUnsafeBytes { bytes in
                withUnsafePointer(to: &address) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(fd, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
            guard sent == request.count else { continue }
            var buffer = [UInt8](repeating: 0, count: 512)
            let read = buffer.withUnsafeMutableBytes { recv(fd, $0.baseAddress, 512, 0) }
            guard read > 20, Array(buffer[8 ..< 20]) == transaction else { continue }
            var offset = 20
            while offset + 4 <= read {
                let type = Int(buffer[offset]) << 8 | Int(buffer[offset + 1])
                let length = Int(buffer[offset + 2]) << 8 | Int(buffer[offset + 3])
                let value = offset + 4
                if type == 0x0020, length >= 8, buffer[value + 1] == 1 {
                    let cookie: [UInt8] = [0x21, 0x12, 0xA4, 0x42]
                    return (0 ..< 4).map { String(buffer[value + 4 + $0] ^ cookie[$0]) }.joined(separator: ".")
                }
                offset = value + (length + 3) / 4 * 4
            }
        }
        return nil
    }

    /// IPv4 addresses of a name through the system resolver.
    nonisolated static func resolve(_ host: String) -> [String] {
        var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_STREAM, ai_protocol: 0,
                             ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0 else { return [] }
        defer { freeaddrinfo(result) }
        var addresses: [String] = []
        var entry = result
        while let info = entry {
            if let raw = info.pointee.ai_addr {
                let address = raw.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                addresses.append(String(cString: inet_ntoa(address)))
            }
            entry = info.pointee.ai_next
        }
        return Array(NSOrderedSet(array: addresses)) as? [String] ?? addresses
    }
}
