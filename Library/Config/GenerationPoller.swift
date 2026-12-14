import Foundation

/// VPN4TV: GenerationWatch at work in the app: started once, it runs while the
/// app does, on a queue of its own. The key server and its mirror are asked
/// past the tunnel when there is one to go past (PastTunnel: the number matters
/// most when the tunnel carries nothing), then the app's usual way; a key is
/// refreshed as the hourly update refreshes it (Profile.updateRemoteProfile: a
/// changed key reloads the running tunnel), that download past the tunnel first.
///
/// Not in the tunnel's extension: while the app is closed the keys wait for it,
/// as their hourly updates do.
public enum GenerationPoller {
    private static let queue = DispatchQueue(label: "com.vpn4tv.generation-watch", qos: .utility)
    private static let lock = NSLock()
    private static var watch: GenerationWatch?

    private static let wait: TimeInterval = 5
    private static let endpoints = ["https://api.vpn4tv.com/gen", "https://bell.a4e.ar/gen"]

    public static func start() {
        lock.lock()
        defer { lock.unlock() }
        guard watch == nil else { return }
        let watch = GenerationWatch(
            schedule: { delay, action in queue.asyncAfter(deadline: .now() + delay, execute: action) },
            random: { $0 > 0 ? TimeInterval.random(in: 0 ... $0) : 0 },
            ask: { blocking { await ask() } },
            known: { blocking { await known() } },
            refresh: { id in blocking { await refresh(id) } }
        )
        self.watch = watch
        watch.start()
    }

    /// The watch's calls are plain ones on its own queue: the answer of an async call is waited for there.
    private static func blocking<T>(_ work: @escaping () async -> T) -> T {
        let done = DispatchSemaphore(value: 0)
        var result: T!
        Task.detached(priority: .utility) {
            result = await work()
            done.signal()
        }
        done.wait()
        return result
    }

    private static func ask() async -> GenerationWatch.Answer? {
        for endpoint in endpoints {
            guard let response = await PastTunnel.fetch(endpoint, timeout: wait), response.status == 200,
                  let text = String(data: response.body.prefix(256), encoding: .utf8),
                  let answer = GenerationWatch.parse(text) else { continue }
            return answer
        }
        for endpoint in endpoints {
            guard let response = try? await InfraAnchor.fetch(endpoint, timeout: wait, quick: true), response.status == 200,
                  let text = String(data: response.body.prefix(256), encoding: .utf8),
                  let answer = GenerationWatch.parse(text) else { continue }
            return answer
        }
        return nil
    }

    private static func ownKey(_ profile: Profile) -> Bool {
        guard profile.type == .remote, let link = profile.remoteURL, let host = URL(string: link)?.host?.lowercased() else { return false }
        return InfraAnchor.hosts.contains(host)
    }

    private static func known() async -> [Int64: Int64] {
        guard let profiles = try? await ProfileManager.list() else { return [:] }
        var known: [Int64: Int64] = [:]
        for profile in profiles where ownKey(profile) {
            if let id = profile.id, let generation = await SubscriptionInfo.generation(profileID: id) {
                known[id] = generation
            }
        }
        return known
    }

    private static func refresh(_ id: Int64) async -> Bool {
        guard let profile = try? await ProfileManager.get(id) else { return true }
        do {
            NSLog("VPN4TV: key refresh: the key server called for it")
            try await profile.updateRemoteProfile(pastTunnelFirst: true)
            return true
        } catch {
            NSLog("VPN4TV: key refresh on the server's call failed: \(String(describing: type(of: error)))")
            return false
        }
    }
}
