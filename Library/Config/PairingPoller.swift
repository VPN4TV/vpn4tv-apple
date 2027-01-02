import Foundation

/// VPN4TV: one question of the add-key screen, «has the bot sent anything for
/// this id?»: a long poll that the server holds until it has something to say.
///
/// The mirror used to be asked only after the main address had had its full
/// time, 45 s. Where a network drops what goes to api.vpn4tv.com without a word,
/// the screen was closed by then. Now the other places join as soon as the first
/// has failed or has not CONNECTED within `joinAfter`. The first keeps its own
/// time meanwhile, so a network that is slow and not closed loses nothing. A
/// place that failed is asked again for as long as another one is still trying:
/// the mirror may answer with an error while our server restarts, and a silent
/// main address takes its time to give up. The place that answered is the first
/// to be asked from then on. Where none of them lets anybody in, the mirrors of
/// the signed list are asked as well (Mirrors). As PairingPoller.kt on Android.
public final class PairingPoller: @unchecked Sendable {
    /// One place to ask at.
    public struct Place: Sendable {
        /// The same for the same place, whatever is asked.
        let name: String
        let url: String
        /// Calls back when the connection stands (TLS included); gives a good answer, throws for anything else. Cancelled, it lets go of the connection.
        let ask: @Sendable (_ connected: @escaping @Sendable () -> Void) async throws -> InfraAnchor.Response
    }

    /// Where a question for an id can be asked.
    struct Places: Sendable {
        /// The ones the app knows by itself, the main one first.
        var usual: @Sendable (_ id: String) -> [Place]
        /// At the mirror that let a request through within the day: asked along with the first.
        var known: @Sendable (_ id: String) -> [Place] = { _ in [] }
        /// At every mirror of the list: once per question, when none of the usual ones has connected.
        var others: @Sendable (_ id: String) async -> [Place] = { _ in [] }
        /// The server answered there.
        var answered: @Sendable (_ place: Place) -> Void = { _ in }
    }

    struct Times: Sendable {
        var joinAfter: TimeInterval = 5
        var othersAfter: TimeInterval = 10
        var longPause: TimeInterval = 5
    }

    public enum Answer {
        /// What our server has said, and where.
        case json([String: Any], url: String)
        /// No place answered. `reached`: a connection stood all the same: our server is at fault, or held the question to the end.
        case nobody(reached: Bool)
    }

    /// Which of the places answered last.
    final class Working: @unchecked Sendable {
        private let lock = NSLock()
        private var value = ""
        var name: String {
            get { lock.lock(); defer { lock.unlock() }; return value }
            set { lock.lock(); defer { lock.unlock() }; value = newValue }
        }

        /// For as long as the app runs: the next screen starts with the place that works here.
        static let last = Working()
    }

    private enum Event: Sendable {
        case ended(Int, InfraAnchor.Response?, stood: Bool)
        /// The first place has had its time to connect: the others too.
        case join
        case again(Int)
        /// None of the usual places has connected in its time: the others of the list.
        case search
        case more([Place], all: Bool)
        case stop
    }

    /// Connections of one question: whether one ever stood, and how many do now.
    private final class Here: @unchecked Sendable {
        private let lock = NSLock()
        private var standing = 0
        private var ever = false
        var connected: Bool { lock.lock(); defer { lock.unlock() }; return ever }
        var count: Int { lock.lock(); defer { lock.unlock() }; return standing }
        func begin() { lock.lock(); ever = true; standing += 1; lock.unlock() }
        func end() { lock.lock(); standing -= 1; lock.unlock() }
    }

    /// One connection, counted while it stands. The beginning may come late, from a request that is not waited for any more: then it counts for nothing.
    private final class Standing: @unchecked Sendable {
        private let here: Here
        private let lock = NSLock()
        private var ended = false
        private var stands = false
        init(_ here: Here) { self.here = here }
        var begun: Bool { lock.lock(); defer { lock.unlock() }; return stands }
        func begin() {
            lock.lock()
            defer { lock.unlock() }
            guard !ended, !stands else { return }
            stands = true
            here.begin()
        }

        func end() {
            lock.lock()
            defer { lock.unlock() }
            guard !ended else { return }
            ended = true
            if stands { here.end() }
        }
    }

    private let places: Places
    private let times: Times
    private let working: Working

    init(places: Places, times: Times = Times(), working: Working = .last) {
        self.places = places
        self.times = times
        self.working = working
    }

    /// One question, at one place or at several; the first answer ends it, and so does a cancel.
    public func ask(_ id: String) async -> Answer {
        var send: AsyncStream<Event>.Continuation!
        let events = AsyncStream<Event>(bufferingPolicy: .unbounded) { send = $0 }
        let tell = send!
        var tasks: [Task<Void, Never>] = []
        defer { tasks.forEach { $0.cancel() } }
        let here = Here()

        var all = places.usual(id)
        let usual = all.count
        let first = working.name
        let order = all.indices.filter { all[$0].name == first } + all.indices.filter { all[$0].name != first }
        var asked = Set<Int>()
        var open = 0
        var reached = false
        // The mirrors of the list have been asked for; and whether their addresses are still to come.
        var searched = false
        var due = false

        func ask(at number: Int) {
            asked.insert(number)
            open += 1
            let place = all[number]
            tasks.append(Task {
                let stands = Standing(here)
                let response = try? await place.ask { stands.begin() }
                stands.end()
                tell.yield(.ended(number, response, stood: stands.begun))
            })
        }
        func later(_ after: TimeInterval, _ event: Event) {
            tasks.append(Task {
                try? await Task.sleep(nanoseconds: UInt64(after * Double(NSEC_PER_SEC)))
                if !Task.isCancelled { tell.yield(event) }
            })
        }
        func search() {
            guard !searched else { return }
            searched = true
            due = true
            let others = places.others
            // Not ended with the question: a list that has come is kept.
            Task { tell.yield(.more(await others(id), all: true)) }
        }

        guard let start = order.first else { return .nobody(reached: false) }
        ask(at: start)
        later(times.joinAfter, .join)
        later(times.othersAfter, .search)
        let known = places.known(id)
        if !known.isEmpty { tell.yield(.more(known, all: false)) }

        return await withTaskCancellationHandler {
            for await event in events {
                switch event {
                case .stop:
                    return .nobody(reached: reached)
                case .join:
                    // Not even a connection yet: the other places too, the first goes on.
                    if !here.connected { order.filter { !asked.contains($0) }.forEach { ask(at: $0) } }
                case .search:
                    if !here.connected { search() }
                case let .more(found, last):
                    if last { due = false }
                    for place in found where !all.contains(where: { $0.name == place.name }) {
                        all.append(place)
                        ask(at: all.count - 1)
                    }
                    // Nothing new, and the usual ones have given up meanwhile.
                    if open == 0, !due { return .nobody(reached: reached) }
                case let .again(number):
                    // Not while another one holds the question.
                    if here.count == 0 { ask(at: number) }
                case let .ended(number, response, stood):
                    open -= 1
                    reached = reached || stood
                    // A page of the network's own (a login, a notice of the provider) is no answer of ours.
                    if let response, response.isSuccess, let json = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any] {
                        // A mirror has no place among the usual ones: it is remembered elsewhere.
                        if number < usual { working.name = all[number].name }
                        places.answered(all[number])
                        return .json(json, url: all[number].url)
                    }
                    if let next = order.first(where: { !asked.contains($0) }) { ask(at: next) }
                    // Every place has failed and none was even reached: the network is shut to them.
                    if open == 0, !reached { search() }
                    if open == 0, due { continue }
                    guard open > 0 else { return .nobody(reached: reached) }
                    // Another one may be silent for long: this one again meanwhile.
                    later(times.longPause, .again(number))
                }
            }
            return .nobody(reached: reached)
        } onCancel: {
            tell.yield(.stop)
        }
    }
}

extension PairingPoller {
    /// Our server, its mirror and the mirrors of the signed list, for the question `rest` makes of an id («/poll?uuid=…»).
    public convenience init(headers: [String: String], timeout: TimeInterval, mirrors: Mirrors = .shared, rest: @escaping @Sendable (_ id: String) -> String) {
        @Sendable func at(_ base: String, _ id: String, _ addresses: [String]) -> [Place] {
            let url = base + rest(id)
            return [nil, addresses.first].enumerated().compactMap { number, address in
                // By its name; and by the address known for it, for a DNS that does not know the name or gives another address.
                if number == 1, address == nil { return nil }
                return Place(name: base + (address == nil ? "" : " by its address"), url: url) { connected in
                    try await InfraAnchor.connectionGet(url, address: address, headers: headers, timeout: timeout, connected: connected)
                }
            }
        }
        self.init(places: Places(
            usual: { id in at("https://api.vpn4tv.com", id, []) + at("https://\(InfraAnchor.sni)", id, [InfraAnchor.ip]) },
            known: { id in mirrors.last.map { at($0.base, id, $0.addresses) } ?? [] },
            others: { id in
                await mirrors.refresh()
                return (mirrors.list?.mirrors ?? []).flatMap { at($0.base, id, $0.addresses) }
            },
            answered: { mirrors.worked($0.url) }
        ))
    }
}
