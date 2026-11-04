import Foundation

/// Outline dynamic access keys (ssconf://).
///
/// The provider rotates servers behind such a key, so resolving it once — which
/// the backend used to do — hands the user a snapshot that goes stale. Outline's
/// own clients fetch the key before connecting; so do we, right before the
/// bridges start.
///
/// This runs inside the network extension, which is where the bridge lives and
/// where network access exists at that moment. The last key that worked is kept
/// in the shared app group, so a blocked or dead key host falls back to it
/// instead of leaving the user with a dead endpoint.
public enum OutlineDynamicKeys {
    private static let fetchTimeout: TimeInterval = 8
    /// VPN4TV: what all the keys together may take (fetchAll).
    private static let overallDeadline: TimeInterval = 5
    private static let cachePrefix = "vpn4tv.outlineKey."

    /// The sidecar without the endpoints that still have no key: a dynamic key that
    /// could not be fetched and never was before. Nil when none is left. The core
    /// takes an empty url for no Shadowsocks at all, i.e. a plain direct dialer, so
    /// such an endpoint would carry traffic past the VPN with the real address, and
    /// 'auto' tends to pick it, the direct path being the fastest. Without its
    /// listener the socks outbound is refused and urltest marks it dead. Every
    /// endpoint names its own port, so dropping one moves no other.
    static func dropUnresolved(_ outlineJSON: String) -> String? {
        guard var root = JSON.object(outlineJSON), let endpoints = root["endpoints"] as? [[String: Any]] else {
            return outlineJSON
        }
        let usable = endpoints.filter {
            !(($0["url"] as? String) ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        }
        for endpoint in endpoints where !usable.contains(where: { $0["port"] as? Int == endpoint["port"] as? Int }) {
            NSLog("[VPN4TV] outline endpoint on port \(endpoint["port"] ?? "?") has no key yet, left out")
        }
        if usable.isEmpty { return nil }
        if usable.count == endpoints.count { return outlineJSON }
        root["endpoints"] = usable
        return BridgeAuth.serialize(root) ?? outlineJSON
    }

    /// Resolve every dynamic key in the outline sidecar; returns it unchanged
    /// when there is nothing to do. Never throws — a failure keeps the previous
    /// key, because an unreachable key host is not a reason to drop the server.
    public static func resolve(_ outlineJSON: String) async -> String {
        guard let data = outlineJSON.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var endpoints = root["endpoints"] as? [[String: Any]],
              endpoints.contains(where: { ($0["dynamicUrl"] as? String)?.isEmpty == false })
        else {
            return outlineJSON
        }

        var changed = false
        let dynamic = endpoints.indices.compactMap { index -> (Int, String)? in
            guard let dynamicURL = endpoints[index]["dynamicUrl"] as? String, !dynamicURL.isEmpty else { return nil }
            return (index, dynamicURL)
        }
        let fetchedKeys = await fetchAll(dynamic)
        for (index, dynamicURL) in dynamic {
            let fetched = fetchedKeys[index]
            let url = fetched ?? cachedKey(for: dynamicURL)
            guard let url else {
                NSLog("[VPN4TV] no key available for \(dynamicURL)")
                continue
            }
            if fetched != nil {
                cache(url, for: dynamicURL)
            }
            if endpoints[index]["url"] as? String != url {
                endpoints[index]["url"] = url
                changed = true
            }
        }
        guard changed else { return outlineJSON }

        var updated = root
        updated["endpoints"] = endpoints
        guard let out = try? JSONSerialization.data(withJSONObject: updated),
              let text = String(data: out, encoding: .utf8)
        else {
            return outlineJSON
        }
        return text
    }

    /// VPN4TV: every key at once, within one deadline. One after another,
    /// each up to fetchTimeout, they held the bridges, and so the tunnel's
    /// start, for as long as the slow key hosts took together. A key not here
    /// by the deadline falls back to the cached one. Index -> key.
    private static func fetchAll(_ keys: [(Int, String)]) async -> [Int: String] {
        if keys.isEmpty { return [:] }
        return await withTaskGroup(of: (Int, String?)?.self) { group in
            for (index, url) in keys {
                group.addTask { (index, await fetchKey(url)) }
            }
            // The deadline: a child that answers nil.
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(overallDeadline * 1_000_000_000))
                return nil
            }
            var out: [Int: String] = [:]
            var left = keys.count
            while left > 0, let item = await group.next() {
                guard let item else {
                    NSLog("[VPN4TV] dynamic keys: \(left) not fetched within \(Int(overallDeadline)) s, using the cached ones")
                    break
                }
                left -= 1
                if let key = item.1 { out[item.0] = key }
            }
            group.cancelAll()
            return out
        }
    }

    private static func fetchKey(_ urlString: String) async -> String? {
        guard let url = URL(string: urlString) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = fetchTimeout
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
                NSLog("[VPN4TV] dynamic key request failed for \(urlString)")
                return nil
            }
            guard let key = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return nil
            }
            return shadowsocksURL(from: key, name: url.host ?? "Outline")
        } catch {
            NSLog("[VPN4TV] dynamic key fetch error: \(error.localizedDescription)")
            return nil
        }
    }

    /// SIP002, the shape the outline bridge already takes.
    private static func shadowsocksURL(from key: [String: Any], name: String) -> String? {
        guard let server = key["server"] as? String, !server.isEmpty,
              let port = key["server_port"] as? Int, port > 0,
              let password = key["password"] as? String, !password.isEmpty,
              let method = key["method"] as? String, !method.isEmpty
        else {
            NSLog("[VPN4TV] dynamic key is missing required fields")
            return nil
        }
        let userInfo = Data("\(method):\(password)".utf8).base64EncodedString()
        let host = server.contains(":") ? "[\(server)]" : server
        var query = ""
        if let prefix = key["prefix"] as? String, !prefix.isEmpty {
            var components = URLComponents()
            components.queryItems = [URLQueryItem(name: "prefix", value: prefix)]
            query = "?" + (components.percentEncodedQuery ?? "")
        }
        let tag = name.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? name
        return "ss://\(userInfo)@\(host):\(port)\(query)#\(tag)"
    }

    // The app group is what the extension and the app share; a plain file write
    // from the extension would not be visible to the app.
    private static var store: UserDefaults? {
        UserDefaults(suiteName: FilePath.groupName)
    }

    private static func cachedKey(for dynamicURL: String) -> String? {
        store?.string(forKey: cachePrefix + dynamicURL)
    }

    private static func cache(_ url: String, for dynamicURL: String) {
        store?.set(url, forKey: cachePrefix + dynamicURL)
    }
}
