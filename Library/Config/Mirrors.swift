import Foundation
import os

/// VPN4TV: the mirrors of the signed list (MirrorList) as this device knows
/// them: the newest list so far, the door our server was last reached by, and
/// the getting of a newer list. In the App Group's defaults, so the app and the
/// tunnel's extension go by the same.
public final class Mirrors: @unchecked Sendable {
    public static let shared = Mirrors()

    private static let logger = Logger(category: "Mirrors")
    private static let dataKey = "vpn4tv.mirrors.d"
    private static let signatureKey = "vpn4tv.mirrors.s"
    private static let listTimeKey = "vpn4tv.mirrors.at"
    private static let doorKey = "vpn4tv.mirrors.door"
    private static let doorTimeKey = "vpn4tv.mirrors.door.at"
    private static let day: TimeInterval = 24 * 3600
    private static let placeTimeout: TimeInterval = 8
    private static let mostBytes = 64 * 1024

    private let store: UserDefaults
    private let keys: MirrorList.Keys
    private let own: MirrorList?
    private let othersWait: TimeInterval
    private let now: @Sendable () -> Date
    /// A plain request without anything of ours in it (the places are other people's): the body of a good answer.
    private let ask: @Sendable (_ place: String, _ timeout: TimeInterval) async throws -> Data

    private let lock = NSLock()
    private var current: MirrorList?
    private var hasRead = false
    private var refreshing: Task<Void, Never>?
    private var nextAt = Date.distantPast
    private var failures = 0

    init(
        store: UserDefaults? = nil,
        keys: MirrorList.Keys = .own,
        own: MirrorList? = MirrorList.builtIn,
        othersWait: TimeInterval = 2,
        now: @escaping @Sendable () -> Date = { Date() },
        ask: @escaping @Sendable (String, TimeInterval) async throws -> Data = Mirrors.askPlace
    ) {
        self.store = store ?? UserDefaults(suiteName: FilePath.groupName) ?? .standard
        self.keys = keys
        self.own = own
        self.othersWait = othersWait
        self.now = now
        self.ask = ask
    }

    // MARK: - the list

    /// The best list so far: the one kept from the last time or the one the app came with.
    public var list: MirrorList? {
        lock.lock()
        defer { lock.unlock() }
        return listLocked()
    }

    private func listLocked() -> MirrorList? {
        if !hasRead {
            hasRead = true
            let kept = MirrorList.check(data: store.string(forKey: Self.dataKey) ?? "", signature: store.string(forKey: Self.signatureKey) ?? "", keys: keys)
            current = MirrorList.choose(own, [kept].compactMap { $0 })
        }
        return current
    }

    /// What follows the host in a link («/configs/…») at every door of the list, in its order.
    public func at(_ rest: String, except: MirrorList.Mirror? = nil) -> [String] {
        (list?.mirrors ?? []).filter { $0.base != except?.base }.map { $0.base + rest }
    }

    // MARK: - the door that worked

    /// The mirror a request got through by within the last day: the next one starts there. Nil: with the usual two.
    public var last: MirrorList.Mirror? {
        guard let base = store.string(forKey: Self.doorKey), let at = store.object(forKey: Self.doorTimeKey) as? Date,
              (0 ..< Self.day).contains(now().timeIntervalSince(at)) else { return nil }
        // Still in the list: a door taken out of it is not used any more.
        return list?.mirrors.first { $0.base == base }
    }

    /// The server answered at this address: remembered when it is a mirror's, and one of the usual two ends that.
    public func worked(_ url: String) {
        if let door = list?.mirrors.first(where: { url.hasPrefix($0.base + "/") }) {
            if last?.base != door.base {
                Self.logger.info("our server answered through \(door.host, privacy: .public)")
            }
            store.set(door.base, forKey: Self.doorKey)
            store.set(now(), forKey: Self.doorTimeKey)
        } else if store.string(forKey: Self.doorKey) != nil, let host = URL(string: url)?.host, InfraAnchor.hosts.contains(host) {
            store.removeObject(forKey: Self.doorKey)
            store.removeObject(forKey: Self.doorTimeKey)
        }
    }

    // MARK: - getting the list

    /// Asks every place for the list at once and takes the best of what comes:
    /// the first good one, and what the others bring within two seconds of it.
    /// Not more often than MirrorList.pause says; who comes too early goes by
    /// the list there is, who comes while another asks waits for that. Ten
    /// seconds or so at most.
    public func refresh() async {
        await refreshTask()?.value
    }

    private func refreshTask() -> Task<Void, Never>? {
        lock.lock()
        defer { lock.unlock() }
        if let refreshing { return refreshing }
        guard now() >= nextAt else { return nil }
        let task = Task { await self.fetchList() }
        refreshing = task
        return task
    }

    /// Once a week while everything works, so that the list is there on the day it is needed.
    public func refreshWeekly() async {
        if let at = store.object(forKey: Self.listTimeKey) as? Date, (0 ..< 7 * Self.day).contains(now().timeIntervalSince(at)) { return }
        await refresh()
    }

    private func fetchList() async {
        let have = list
        var places = MirrorList.ownPlaces
        for place in have?.places ?? [] where !places.contains(place) { places.append(place) }
        finish(have, await receive(places))
    }

    private func finish(_ have: MirrorList?, _ received: [MirrorList]) {
        lock.lock()
        defer { lock.unlock() }
        refreshing = nil
        failures = received.isEmpty ? failures + 1 : 0
        nextAt = now().addingTimeInterval(MirrorList.pause(afterFailures: failures))
        if received.isEmpty {
            Self.logger.warning("no list came")
            return
        }
        store.set(now(), forKey: Self.listTimeKey)
        let chosen = MirrorList.choose(have, received)
        Self.logger.info("a list came from \(received.count, privacy: .public) places, \(chosen?.mirrors.count ?? 0, privacy: .public) doors")
        if let chosen, chosen.data != have?.data {
            current = chosen
            store.set(chosen.data, forKey: Self.dataKey)
            store.set(chosen.signature, forKey: Self.signatureKey)
        }
    }

    private func receive(_ places: [String]) async -> [MirrorList] {
        enum Event { case answer(MirrorList?), enough }
        let wait = othersWait
        return await withTaskGroup(of: Event.self) { group in
            for place in places {
                group.addTask { .answer(await self.askOne(place)) }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64((Self.placeTimeout + wait) * Double(NSEC_PER_SEC)))
                return .enough
            }
            var received: [MirrorList] = []
            var open = places.count
            for await event in group {
                guard case let .answer(list) = event else { break }
                open -= 1
                if let list {
                    if received.isEmpty {
                        group.addTask {
                            try? await Task.sleep(nanoseconds: UInt64(wait * Double(NSEC_PER_SEC)))
                            return .enough
                        }
                    }
                    received.append(list)
                }
                if open == 0 { break }
            }
            group.cancelAll()
            return received
        }
    }

    private func askOne(_ place: String) async -> MirrorList? {
        do {
            let body = try await ask(place, Self.placeTimeout).prefix(Self.mostBytes)
            guard let list = MirrorList.find(in: String(decoding: body, as: UTF8.self), keys: keys) else { throw URLError(.cannotParseResponse) }
            return list
        } catch {
            if !Task.isCancelled {
                Self.logger.warning("\(URL(string: place)?.host ?? "a place", privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
            return nil
        }
    }

    private static let plainSession: URLSession = {
        // Nothing kept: no cookies, no cache, no login of ours.
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = placeTimeout
        config.timeoutIntervalForResource = placeTimeout
        return URLSession(configuration: config)
    }()

    /// Past the tunnel while there is one to go past, else as the app goes out.
    static func askPlace(_ place: String, _ timeout: TimeInterval) async throws -> Data {
        if let response = await PastTunnel.fetch(place, timeout: timeout), response.status == 200 { return response.body }
        guard let url = URL(string: place) else { throw URLError(.badURL) }
        let (data, response) = try await plainSession.data(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }
}
