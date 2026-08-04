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
    private static let cachePrefix = "vpn4tv.outlineKey."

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
        for index in endpoints.indices {
            guard let dynamicURL = endpoints[index]["dynamicUrl"] as? String, !dynamicURL.isEmpty else {
                continue
            }
            let fetched = await fetchKey(dynamicURL)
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
