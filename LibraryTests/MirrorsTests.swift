import CryptoKit
@testable import Library
import XCTest

/// The signed list of mirrors (MirrorList, Mirrors) and the chain of requests over it (InfraAnchor.fetch): the same cases as MirrorsTest.kt on Android.
final class MirrorsTests: XCTestCase {
    private static let main = P256.Signing.PrivateKey()
    private static let reserve = P256.Signing.PrivateKey()
    private static let stranger = P256.Signing.PrivateKey()
    static let keys = MirrorList.Keys(main: main.publicKey.derRepresentation.base64EncodedString(), reserve: reserve.publicKey.derRepresentation.base64EncodedString())

    private static func link(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func sign(_ list: String, _ key: P256.Signing.PrivateKey = main) -> (data: String, signature: String) {
        let data = link(Data(list.utf8))
        return (data, link(try! key.signature(for: Data(data.utf8)).derRepresentation))
    }

    static func read(_ list: String, _ key: P256.Signing.PrivateKey = main) -> MirrorList? {
        let signed = sign(list, key)
        return MirrorList.check(data: signed.data, signature: signed.signature, keys: keys)
    }

    private static func file(_ list: String, _ key: P256.Signing.PrivateKey = main) -> String {
        let signed = sign(list, key)
        return #"{"v":1,"d":"\#(signed.data)","s":"\#(signed.signature)"}"#
    }

    static func of(_ number: Int, _ bases: String...) -> String {
        #"{"seq":\#(number),"hosts":[\#(bases.map { #"{"u":"\#($0)","ip":["192.0.2.1"]}"# }.joined(separator: ","))]}"#
    }

    private func numbered(_ number: Int, _ key: P256.Signing.PrivateKey = main) -> MirrorList { Self.read(Self.of(number), key)! }

    /// Defaults of their own for every test.
    static func store(_ name: String = UUID().uuidString) -> UserDefaults {
        let defaults = UserDefaults(suiteName: "vpn4tv.tests.\(name)")!
        defaults.removePersistentDomain(forName: "vpn4tv.tests.\(name)")
        return defaults
    }

    func testTheListOfTheBuildIsSignedAndHasADoor() throws {
        let built = try XCTUnwrap(MirrorList.builtIn, "write it anew: its signature is not good")
        XCTAssertFalse(built.mirrors.isEmpty)
        XCTAssertTrue(built.mirrors.allSatisfy { $0.base.hasPrefix("https://") && !$0.addresses.isEmpty })
        XCTAssertGreaterThanOrEqual(built.number, 1_798_467_702)
        XCTAssertFalse(built.byReserve)
        var changed = Array(MirrorList.builtInData)
        changed[20] = changed[20] == "A" ? "B" : "A"
        XCTAssertNil(MirrorList.check(data: String(changed), signature: MirrorList.builtInSignature))
        XCTAssertNil(MirrorList.check(data: MirrorList.builtInData, signature: MirrorList.builtInSignature.dropLast(4) + "AAAA"))
        XCTAssertNil(MirrorList.check(data: "", signature: ""))
        XCTAssertNil(Self.read(Self.of(5), Self.stranger), "another key")
    }

    func testTheFileIsFoundInWhateverItIsWrappedIn() throws {
        let file = #"{"v":1,"d":"\#(MirrorList.builtInData)","s":"\#(MirrorList.builtInSignature)"}"#
        let document = #"{"name":"projects/x/documents/m/list","fields":{"j":{"stringValue":"\#(file.replacingOccurrences(of: "\"", with: "\\\""))"}}}"#
        for answer in [file, file + "\n", document, "junk before \(file) and after"] {
            XCTAssertNotNil(MirrorList.find(in: answer), String(answer.prefix(30)))
        }
        for answer in ["", "{}", #"{"v":2,"d":"a","s":"b"}"#, "<html>403</html>"] {
            XCTAssertNil(MirrorList.find(in: answer))
        }
    }

    func testWhatIsNotUnderstoodIsPassedOverOneByOne() throws {
        let list = try XCTUnwrap(Self.read(#"""
        {"seq":7,"new":{"a":1},"hosts":[
          {"u":"https://one.example","ip":["192.0.2.1","2001:db8::1","300.1.1.1","1","x",5],"later":true},
          {"u":"http://plain.example"}, {"u":"https://"}, {"u":5}, "text", null, {"ip":["192.0.2.2"]},
          {"u":"https://Two.example:8443/way/","ip":[]}, {"u":"https://user@three.example"}, {"u":"https://four.example/?q=1"}
         ],"lists":["https://list.example/m.json","ftp://no",7]}
        """#))
        XCTAssertEqual(list.mirrors.map { "\($0.base) \($0.host) \($0.addresses)" }, [#"https://one.example one.example ["192.0.2.1"]"#, "https://Two.example:8443/way two.example []"])
        XCTAssertEqual(list.places, ["https://list.example/m.json"])
        XCTAssertEqual(Self.read(#"{"seq":8,"hosts":[]}"#)?.mirrors, [], "an empty list is a good one: the last door taken back")
        XCTAssertNil(Self.read(#"{"hosts":[]}"#), "no number")
        XCTAssertNil(Self.read("[1,2]"), "no list at all")
    }

    func testTheNewestListWinsAndTheReserveKeyTakesAStolenOneBack() {
        func number(_ have: MirrorList?, _ received: MirrorList...) -> Int64? { MirrorList.choose(have, received)?.number }
        XCTAssertEqual(number(numbered(5), numbered(7), numbered(9), numbered(8)), 9)
        XCTAssertEqual(number(numbered(5), numbered(3), numbered(4)), 5)
        XCTAssertEqual(number(numbered(5)), 5)
        XCTAssertEqual(number(nil, numbered(3)), 3)
        XCTAssertNil(number(nil))
        let thief = numbered(999_999), ours = numbered(10, Self.reserve)
        XCTAssertEqual(number(numbered(5), thief, ours), 10)
        XCTAssertEqual(number(thief, ours), 10)
        XCTAssertEqual(number(ours, numbered(1_000_000)), 10)
        XCTAssertEqual(number(ours, numbered(1_000_000), numbered(11, Self.reserve)), 11)
        XCTAssertEqual([0, 1, 2, 3, 4, 5, 6, 7, 1000].map(MirrorList.pause), [600, 30, 60, 120, 240, 480, 600, 600, 600])
    }

    /// A clock and the places that were asked.
    private final class World: @unchecked Sendable {
        private let lock = NSLock()
        private var time = Date(timeIntervalSince1970: 1_800_000_000)
        private var hosts: [String] = []
        var now: Date { lock.lock(); defer { lock.unlock() }; return time }
        func go(_ seconds: TimeInterval) { lock.lock(); time += seconds; lock.unlock() }
        func note(_ host: String) { lock.lock(); hosts.append(host); lock.unlock() }
        var asked: Int { lock.lock(); defer { lock.unlock() }; return hosts.count }
    }

    func testTheListIsAskedForEverywhereAndTheBestOfWhatCameIsKept() async {
        let world = World(), store = Self.store()
        func create() -> Mirrors {
            Mirrors(store: store, keys: Self.keys, own: Self.read(Self.of(5, "https://old.example")), othersWait: 0.05, now: { world.now }) { place, _ in
                let host = URL(string: place)!.host!
                world.note(host)
                if host.hasPrefix("firestore") { return Data(Self.file(Self.of(7, "https://new.example")).utf8) }
                if host.hasPrefix("fastly") { return Data(Self.file(Self.of(999, "https://thief.example"), Self.stranger).utf8) }
                throw URLError(.timedOut)
            }
        }
        var mirrors = create()
        XCTAssertEqual(mirrors.at("/x"), ["https://old.example/x"])
        let first = mirrors
        async let one: Void = first.refresh()
        async let two: Void = first.refresh()
        _ = await (one, two)
        XCTAssertEqual(mirrors.at("/x"), ["https://new.example/x"])
        XCTAssertEqual(world.asked, 3, "who comes while another asks waits for that")
        await mirrors.refresh()
        XCTAssertEqual(world.asked, 3, "not so soon again")
        world.go(11 * 60)
        await mirrors.refresh()
        XCTAssertEqual(world.asked, 6)
        mirrors = create()
        XCTAssertEqual(mirrors.at("/x"), ["https://new.example/x"], "kept for the next run")
        await mirrors.refreshWeekly()
        XCTAssertEqual(world.asked, 6)
        world.go(8 * 24 * 3600)
        await mirrors.refreshWeekly()
        XCTAssertEqual(world.asked, 9)
    }

    func testTheDoorThatWorkedIsTheFirstForADay() {
        let world = World()
        let mirrors = Mirrors(store: Self.store(), keys: Self.keys, own: Self.read(Self.of(5, "https://one.example", "https://two.example/way")), now: { world.now }) { _, _ in throw URLError(.timedOut) }
        XCTAssertNil(mirrors.last)
        mirrors.worked("https://two.example/way/configs/1")
        XCTAssertEqual(mirrors.last?.base, "https://two.example/way")
        XCTAssertEqual(mirrors.at("/x", except: mirrors.last), ["https://one.example/x"])
        mirrors.worked("https://elsewhere.example/sub")
        XCTAssertNotNil(mirrors.last, "somebody else's server says nothing")
        world.go(23 * 3600)
        XCTAssertNotNil(mirrors.last)
        world.go(2 * 3600)
        XCTAssertNil(mirrors.last)
        mirrors.worked("https://one.example/gen")
        mirrors.worked("https://api.vpn4tv.com/gen")
        XCTAssertNil(mirrors.last, "the main address is back")
    }

    // MARK: - the chain

    /// Runs the chain against a script: what each way answers for each host, in turn; 0 is a refused connection, -1 a silence.
    private final class Script: @unchecked Sendable {
        private let lock = NSLock()
        private var steps: [String: [Int]]
        private var list: [String] = []
        init(_ steps: [String: [Int]]) { self.steps = steps }
        var asked: [String] { lock.lock(); defer { lock.unlock() }; return list }
        func answer(_ way: String, _ url: String, _ timeout: TimeInterval) throws -> InfraAnchor.Response {
            let host = URL(string: url)!.host!
            let key = "\(way) \(host == "api.vpn4tv.com" ? "api" : host == "bell.a4e.ar" ? "bell" : String(host.prefix { $0 != "." }))"
            lock.lock()
            defer { lock.unlock() }
            list.append("\(key) \(Int(timeout))")
            let status = steps[key]?.isEmpty == false ? steps[key]!.removeFirst() : 0
            if status == -1 { throw URLError(.timedOut) }
            if status == 0 { throw URLError(.cannotConnectToHost) }
            return InfraAnchor.Response(status: status, headers: [:], body: Data())
        }
    }

    private func run(_ steps: [String: [Int]], _ mirrors: Mirrors? = nil, doors: [String] = [], search: Bool = true, link: String = "https://api.vpn4tv.com/configs/1/secret?x=1", notes: Notes = Notes()) async -> (status: Int?, url: String, asked: [String]) {
        let script = Script(steps)
        let own = #"{"seq":5,"hosts":[\#(doors.map { #"{"u":"\#($0)","ip":["192.0.2.1"]}"# }.joined(separator: ","))]}"#
        let ways = InfraAnchor.Ways(
            session: { url, _, timeout in try script.answer("name", url, timeout) },
            address: { url, _, _, timeout in try script.answer("address", url, timeout) },
            mirrors: mirrors ?? Mirrors(store: Self.store(), keys: Self.keys, own: Self.read(own)) { _, _ in throw URLError(.timedOut) },
            pause: 0,
            note: { notes.add("\($1): \($0)") }
        )
        let response = try? await InfraAnchor.fetch(link, headers: [:], timeout: 30, quick: true, search: search, by: ways)
        return (response?.status, response?.url ?? "", script.asked)
    }

    private final class Notes: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func add(_ line: String) { lock.lock(); lines.append(line); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return lines }
    }

    func testTheChainSaysWhoFailedAndHow() async {
        let straight = Notes()
        _ = await run(["name api": [200]], notes: straight)
        XCTAssertEqual(straight.all, [], "straight from the link: nothing to tell")
        let mirrored = Notes()
        _ = await run(["name api": [-1, 0], "name bell": [200]], notes: mirrored)
        XCTAssertEqual(mirrored.all, ["true: https://api.vpn4tv.com/… failed: no answer in 5 s; https://api.vpn4tv.com/… failed: the connection is refused; https://bell.a4e.ar/… answered HTTP 200"])
        let listed = Notes()
        _ = await run(["name one": [502], "address one": [200]], doors: ["https://one.example"], notes: listed)
        XCTAssertEqual(listed.all.count, 1)
        XCTAssertTrue(listed.all[0].hasPrefix("true: https://api.vpn4tv.com/… failed: the connection is refused; https://bell.a4e.ar/… failed: the connection is refused; "), listed.all[0])
        XCTAssertTrue(listed.all[0].hasSuffix("the mirror one.example answered HTTP 200"), listed.all[0])
        XCTAssertTrue(listed.all[0].contains("the mirror one.example answered HTTP 502"), listed.all[0])
        let none = Notes()
        _ = await run([:], doors: ["https://one.example"], notes: none)
        XCTAssertEqual(none.all.count, 1)
        XCTAssertTrue(none.all[0].hasPrefix("false: ") && none.all[0].contains("the mirror's address failed: the connection is refused") && none.all[0].contains("the mirror one.example by its address failed"), none.all[0])
        XCTAssertFalse((mirrored.all + listed.all + none.all).joined().contains("secret"))
    }

    func testTheChainOfTheUsualAddresses() async {
        var result = await run(["name api": [200]])
        XCTAssertEqual(result.asked, ["name api 5"])
        result = await run(["name api": [-1, -1], "name bell": [200]])
        XCTAssertEqual(result.asked, ["name api 5", "name api 5", "name bell 15"])
        XCTAssertEqual(result.url, "https://bell.a4e.ar/configs/1/secret?x=1")
        result = await run(["name api": [502], "name bell": [404]], doors: ["https://one.example"])
        XCTAssertEqual(result.status, 404, "the mirror's answer is final")
        XCTAssertEqual(result.asked, ["name api 5", "name bell 15"])
        result = await run(["name api": [503], "address bell": [200]], doors: ["https://one.example"])
        XCTAssertEqual(result.status, 200)
        XCTAssertEqual(result.asked, ["name api 5", "name bell 15", "address bell 30"], "the way is open: no search for other doors")
        result = await run(["name api": [0], "address bell": [200]], search: false)
        XCTAssertEqual(result.asked, ["name api 5", "name bell 30", "address bell 30"], "a small question searches for nobody")
        result = await run(["name keys": [500]], doors: ["https://one.example"], link: "https://keys.example/sub")
        XCTAssertEqual(result.asked, ["name keys 30"], "somebody else's link knows nothing of our doors")
    }

    func testEveryDoorWhenNeitherOfTheTwoAnswers() async {
        let doors = ["https://one.example", "https://two.example"]
        let own = Self.read(Self.of(5, doors[0], doors[1]))
        let mirrors = Mirrors(store: Self.store(), keys: Self.keys, own: own) { _, _ in throw URLError(.timedOut) }
        var result = await run(["name one": [404], "address two": [200]], mirrors)
        XCTAssertEqual(result.status, 200)
        XCTAssertEqual(result.url, "https://two.example/configs/1/secret?x=1")
        XCTAssertEqual(Array(result.asked.prefix(2)), ["name api 5", "name bell 15"])
        XCTAssertTrue(Set(result.asked.dropFirst(2)).isSuperset(of: ["name two 15", "address two 15"]), "\(result.asked)")
        // The next download begins there, and the main address that answers again ends that.
        result = await run(["name two": [200]], mirrors)
        XCTAssertEqual(result.asked, ["name two 15"])
        result = await run(["name api": [200]], mirrors)
        XCTAssertEqual(result.asked, ["name two 15", "address two 15", "name api 5"])
        XCTAssertNil(mirrors.last)
        // Nobody but a mirror that refuses: its word is said at the end.
        result = await run(["name one": [404]], doors: [doors[0]])
        XCTAssertEqual(result.status, 404)
        result = await run([:], doors: doors)
        XCTAssertNil(result.status)
    }
}
