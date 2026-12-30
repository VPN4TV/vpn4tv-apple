import Foundation
import Network

// VPN4TV: minimal embedded HTTP/1.1 server for LAN profile import — the tvOS
// fallback when Telegram onboarding can't reach the control server. The user
// opens http://<lan-ip>:<port>/<token> (shown + QR) on a phone, pastes a
// key/subscription; we import it. Swift/NWListener port of the Android
// LanImportServer. Security: LAN-only, ephemeral random port, unguessable
// 4-char secret path, alive only while the screen is open (5-min hard cap).
public final class LanImportServer {
    // onImport returns (ok, message) — message is the profile name or an error.
    private let onImport: (String) async -> (Bool, String)
    private let token = LanImportServer.randomToken()
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "vpn4tv.lan-import")
    public private(set) var port: UInt16 = 0

    public init(onImport: @escaping (String) async -> (Bool, String)) {
        self.onImport = onImport
    }

    /// The address of the page itself (`importURL`, this app's or another's), or
    /// of anything else at this device: put where the key belongs it is no key.
    /// Android: 7 of 289 support reports by 2026-12-30.
    static func isPageAddress(_ line: String) -> Bool {
        guard line.hasPrefix("http://") else { return false }
        if line.range(of: "^http://(\\d{1,3}\\.){3}\\d{1,3}:\\d{4,5}/[a-z0-9]{4}/?$", options: .regularExpression) != nil { return true }
        guard let own = lanIPv4() else { return false }
        return line.dropFirst("http://".count).prefix { $0 != ":" && $0 != "/" } == own[...]
    }

    /// http://<lan-ip>:<port>/<token>, or nil until started / no LAN IP.
    public var importURL: String? {
        guard port > 0, let ip = Self.lanIPv4() else { return nil }
        return "http://\(ip):\(port)/\(token)"
    }

    /// VPN4TV: call on the main thread. `onStopped` comes on the main thread
    /// when the server stops by itself, after its 5 minutes or a listener
    /// failure (not after stop()): the address shown is dead by then.
    public func start(onReady: @escaping () -> Void, onStopped: @escaping () -> Void = {}) {
        guard listener == nil else { return }
        do {
            let l = try NWListener(using: .tcp)
            listener = l
            l.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    if let p = l.port {
                        self.port = p.rawValue
                        DispatchQueue.main.async(execute: onReady)
                    }
                case .failed:
                    DispatchQueue.main.async { [weak self] in
                        self?.stopByItself(l, onStopped)
                    }
                default:
                    break
                }
            }
            l.newConnectionHandler = { [weak self] conn in
                self?.handle(conn)
            }
            l.start(queue: queue)
            // Hard backstop: never keep the port open beyond 5 minutes. VPN4TV:
            // only this listener: a restarted server has its own 5 minutes.
            DispatchQueue.main.asyncAfter(deadline: .now() + 300) { [weak self] in
                self?.stopByItself(l, onStopped)
            }
        } catch {
            listener = nil
            DispatchQueue.main.async(execute: onStopped)
        }
    }

    private func stopByItself(_ l: NWListener, _ onStopped: () -> Void) {
        guard listener === l else { return }
        stop()
        onStopped()
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        port = 0
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        receiveRequest(conn, buffer: Data())
    }

    private func receiveRequest(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let error { conn.cancel(); return }
            // Have we got the full header block yet?
            guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                if isComplete || buffer.count > 16 * 1024 { conn.cancel(); return }
                self.receiveRequest(conn, buffer: buffer)
                return
            }
            let headerData = buffer.subdata(in: buffer.startIndex ..< headerEnd.lowerBound)
            let header = String(decoding: headerData, as: UTF8.self)
            let lines = header.components(separatedBy: "\r\n")
            let requestLine = lines.first?.components(separatedBy: " ") ?? []
            guard requestLine.count >= 2 else { self.respond(conn, 400, "text/plain", "bad request"); return }
            let method = requestLine[0]
            let path = requestLine[1].components(separatedBy: "?").first ?? ""
            guard path == "/\(self.token)" else { self.respond(conn, 404, "text/plain", "not found"); return }

            if method == "GET" {
                self.respond(conn, 200, "text/html; charset=utf-8", Self.htmlPage)
                return
            }
            guard method == "POST" else { self.respond(conn, 405, "text/plain", "method not allowed"); return }

            let contentLength = lines.dropFirst().compactMap { line -> Int? in
                let parts = line.split(separator: ":", maxSplits: 1)
                guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" else { return nil }
                return Int(parts[1].trimmingCharacters(in: .whitespaces))
            }.first ?? 0
            guard contentLength > 0, contentLength <= 512 * 1024 else {
                self.respondJSON(conn, ok: false, message: "empty or oversized body"); return
            }
            let bodySoFar = buffer.subdata(in: headerEnd.upperBound ..< buffer.endIndex)
            self.receiveBody(conn, have: bodySoFar, need: contentLength)
        }
    }

    private func receiveBody(_ conn: NWConnection, have: Data, need: Int) {
        if have.count >= need {
            let body = String(decoding: have.prefix(need), as: UTF8.self)
            let config = Self.parseFormField(body, "config") ?? ""
            Task {
                let (ok, message) = config.isEmpty ? (false, "no config provided") : await self.onImport(config)
                self.respondJSON(conn, ok: ok, message: message)
            }
            return
        }
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var have = have
            if let data { have.append(data) }
            if let error { conn.cancel(); return }
            if have.count >= need || isComplete {
                self.receiveBody(conn, have: have, need: need)
            } else {
                self.receiveBody(conn, have: have, need: need)
            }
        }
    }

    private func respond(_ conn: NWConnection, _ code: Int, _ contentType: String, _ body: String) {
        let bytes = Data(body.utf8)
        let status = ["200": "200 OK", "400": "400 Bad Request", "404": "404 Not Found", "405": "405 Method Not Allowed"]["\(code)"] ?? "\(code) Error"
        let head = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(bytes.count)\r\nConnection: close\r\n\r\n"
        conn.send(content: Data(head.utf8) + bytes, completion: .contentProcessed { _ in conn.cancel() })
    }

    private func respondJSON(_ conn: NWConnection, ok: Bool, message: String) {
        let safe = message.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: " ")
        respond(conn, 200, "application/json; charset=utf-8", "{\"ok\":\(ok),\"message\":\"\(safe)\"}")
    }

    private static func parseFormField(_ body: String, _ field: String) -> String? {
        for pair in body.components(separatedBy: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            guard kv.count == 2, kv[0] == field else { continue }
            return kv[1].replacingOccurrences(of: "+", with: " ").removingPercentEncoding
        }
        return nil
    }

    private static func randomToken() -> String {
        let alphabet = Array("23456789abcdefghjkmnpqrstuvwxyz")
        return String((0 ..< 4).map { _ in alphabet[Int.random(in: 0 ..< alphabet.count)] })
    }

    /// First site-local IPv4 on a real LAN interface (en*), excluding the tun.
    static func lanIPv4() -> String? {
        var addr: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(ptr.pointee.ifa_flags)
            guard (flags & IFF_UP) == IFF_UP, (flags & IFF_LOOPBACK) == 0 else { continue }
            guard ptr.pointee.ifa_addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: ptr.pointee.ifa_name)
            guard name.hasPrefix("en") else { continue } // Wi-Fi/Ethernet, not utun/pdp
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(ptr.pointee.ifa_addr, socklen_t(ptr.pointee.ifa_addr.pointee.sa_len),
                           &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                addr = String(cString: host)
                break
            }
        }
        return addr
    }

    private static let htmlPage = """
    <!DOCTYPE html><html lang="ru"><head><meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>VPN4TV</title><style>
    body{font-family:-apple-system,system-ui,sans-serif;background:#0e0e12;color:#fff;margin:0;padding:24px}
    .card{max-width:560px;margin:0 auto}h1{font-size:22px;margin-bottom:4px}
    p{color:#9a9aa6;font-size:14px;line-height:1.4}
    textarea{width:100%;box-sizing:border-box;min-height:140px;margin-top:12px;padding:14px;font-size:16px;border-radius:12px;border:1px solid #2a2a36;background:#16161e;color:#fff;resize:vertical}
    button{width:100%;margin-top:14px;padding:16px;font-size:17px;font-weight:600;border:none;border-radius:12px;background:#4f7cff;color:#fff}
    #status{margin-top:16px;font-size:15px;min-height:22px}.ok{color:#43d17a}.err{color:#ff6b6b}
    </style></head><body><div class="card">
    <h1>Добавить ключ</h1>
    <p>Вставьте ссылку на ключ (https://…) либо ключ сервера vless:// / vmess:// / trojan:// / ss://. Можно несколько строк.</p>
    <textarea id="cfg" placeholder="https://…  или  vless://…" autofocus></textarea>
    <button id="go" onclick="send()">Подключить</button><div id="status"></div></div>
    <script>
    async function send(){var b=document.getElementById('go'),s=document.getElementById('status'),c=document.getElementById('cfg').value.trim();
    if(!c){s.textContent='Вставьте ключ или ссылку';s.className='err';return}
    b.disabled=true;s.textContent='Отправляем…';s.className='';
    try{var r=await fetch(location.pathname,{method:'POST',headers:{'Content-Type':'application/x-www-form-urlencoded'},body:'config='+encodeURIComponent(c)});
    var j=await r.json();if(j.ok){s.textContent='✓ '+(j.message||'Готово — проверьте телевизор');s.className='ok'}
    else{s.textContent='✗ '+(j.message||'Не удалось');s.className='err';b.disabled=false}}
    catch(e){s.textContent='✗ Ошибка соединения с телевизором';s.className='err';b.disabled=false}}
    </script></body></html>
    """
}
