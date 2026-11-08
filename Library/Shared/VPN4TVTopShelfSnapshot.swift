import Foundation

/// VPN4TV: what Apple TV's Top Shelf shows of the VPN (TopShelfExtension),
/// as the app keeps it in the App Group's defaults (VPN4TVTopShelf writes it,
/// on tvOS only): the selected key's servers as its configuration lists them,
/// so they are known while the VPN is off too; the server the app last saw the
/// running core use; the tunnel's state as the app last saw it; and when the
/// key stops working, if its server said so (only to leave the row out: the
/// Top Shelf shows no expiry). Not the key's name.
///
/// This file is compiled into Library and into TopShelfExtension
/// (project.pbxproj, the Library folder's exception for TopShelfExtension): it
/// must keep needing nothing but Foundation.
public struct VPN4TVTopShelfSnapshot: Codable, Equatable {
    public enum State: String, Codable {
        case connected
        case connecting
        case disconnecting
        case disconnected
    }

    /// The members of the selector Home switches servers with ("select",
    /// else the first selector) in the key's order, "auto" among them when
    /// the key has it; empty without a key.
    public var servers: [String]
    /// The selector's choice as the app last saw the running core report it:
    /// "auto" or a server's name with its « · <id>» tail. It may be another
    /// key's (recorded before a switch of key): only a server of `servers`
    /// counts (currentServer).
    public var selected: String?
    /// The server «Авто» had picked then.
    public var autoPick: String?
    public var state: State
    /// When the key stops working (its server's `expire`), if it said.
    public var expires: Date?

    public init(servers: [String] = [], selected: String? = nil, autoPick: String? = nil, state: State = .disconnected, expires: Date? = nil) {
        self.servers = servers
        self.selected = selected
        self.autoPick = autoPick
        self.state = state
        self.expires = expires
    }

    /// The urltest group's tag in the "select" selector: «Авто (лучший)»
    /// (ConfigGenerator).
    public static let autoTag = "auto"

    /// A full row: four square cards span the width of the screen (HIG, Top
    /// Shelf › sectioned content row: provide enough content to constitute a
    /// complete row). Fewer, and the system shows the static image.
    public static let minimumCards = 4

    /// More is no row to scroll through on a TV.
    public static let maximumCards = 100

    // MARK: - the cards

    /// The server chosen last, when it is one of the key's.
    public var currentServer: String? {
        guard let selected, servers.contains(selected) else { return nil }
        return selected
    }

    /// The cards in their order: «Авто (лучший)» when the key has it, the
    /// server chosen last, then the key's other servers in the key's order;
    /// each once.
    public var cardTags: [String] {
        var tags: [String] = []
        var seen = Set<String>()
        func add(_ tag: String) {
            guard !tag.isEmpty, seen.insert(tag).inserted else { return }
            tags.append(tag)
        }
        if servers.contains(Self.autoTag) {
            add(Self.autoTag)
        }
        if let currentServer {
            add(currentServer)
        }
        servers.forEach(add)
        return Array(tags.prefix(Self.maximumCards))
    }

    /// The row is shown: a key with servers, not expired, a full row of cards.
    public func showsCards(at now: Date = Date()) -> Bool {
        if let expires, expires <= now {
            return false
        }
        return cardTags.count >= Self.minimumCards
    }

    /// The server in use as the app names it, for the row's title while the
    /// VPN is on: «Авто — <its pick>» (or «Авто (лучший)» before it picked
    /// one), else the server's whole name with its tail.
    public func serverLabel(auto: String, autoWithPick: (String) -> String) -> String? {
        guard let currentServer else { return nil }
        guard currentServer == Self.autoTag else { return currentServer }
        if let autoPick, !autoPick.isEmpty {
            return autoWithPick(autoPick)
        }
        return auto
    }

    // MARK: - countries

    /// The country a name begins with, for its card's flag: a flag (two
    /// regional indicator symbols), or two capital Latin letters before a
    /// digit, a space, a dash, a dot or nothing («GB85 · 960663»,
    /// «AL10MOBILE», «DE-1»). Not checked against the list of regions: the
    /// card shows a flag only when the extension has one for the code.
    public static func countryCode(of name: String) -> String? {
        let scalars = Array(name.unicodeScalars)
        guard scalars.count >= 2 else { return nil }
        if let first = regionalIndicator(scalars[0]), let second = regionalIndicator(scalars[1]) {
            return first + second
        }
        guard isCapitalLatin(scalars[0]), isCapitalLatin(scalars[1]) else { return nil }
        if scalars.count > 2, CharacterSet.letters.contains(scalars[2]) {
            return nil
        }
        return String(String.UnicodeScalarView(scalars[0 ..< 2]))
    }

    private static func regionalIndicator(_ scalar: Unicode.Scalar) -> String? {
        let base: UInt32 = 0x1F1E6
        guard scalar.value >= base, scalar.value < base + 26,
              let letter = Unicode.Scalar(UInt32(65) + scalar.value - base)
        else {
            return nil
        }
        return String(Character(letter))
    }

    private static func isCapitalLatin(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value >= 65 && scalar.value <= 90
    }

    // MARK: - the App Group

    static let defaultsKey = "vpn4tv.topShelf.snapshot"

    /// The App Group's defaults, the same for the app and the extension.
    public static var groupDefaults: UserDefaults? {
        guard let groupID = Bundle.main.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String else {
            return nil
        }
        return UserDefaults(suiteName: groupID)
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }

    /// What the app kept, nil before it kept anything.
    public static func load(from defaults: UserDefaults? = groupDefaults) -> VPN4TVTopShelfSnapshot? {
        guard let data = defaults?.data(forKey: defaultsKey) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(VPN4TVTopShelfSnapshot.self, from: data)
    }

    /// Kept for the extension; false when nothing changed (or it could not
    /// be kept).
    @discardableResult
    public func save(to defaults: UserDefaults? = groupDefaults) -> Bool {
        guard let defaults, let data = try? Self.encoder().encode(self) else { return false }
        if defaults.data(forKey: Self.defaultsKey) == data {
            return false
        }
        defaults.set(data, forKey: Self.defaultsKey)
        return true
    }
}

/// VPN4TV: the link of a Top Shelf card, vpn4tv://connect?server=<name>: the
/// app connects to that server, or switches to it when the VPN is on
/// (VPN4TVHomeView). Any app on the TV can open it, so the app takes only a
/// server of the selected key and adds nothing by it. The name is encoded
/// whole (spaces, « · », «&», «+»), not as URLComponents leaves «&» and «=».
public enum VPN4TVConnectLink {
    public static let scheme = "vpn4tv"
    public static let host = "connect"
    private static let serverItem = "server"
    /// Longer is not a server's name.
    private static let longest = 512
    /// What stays as it is in the query: RFC 3986's unreserved characters.
    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    public static func url(server: String) -> URL? {
        guard !server.isEmpty, server.utf8.count <= longest,
              let value = server.addingPercentEncoding(withAllowedCharacters: unreserved)
        else {
            return nil
        }
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.percentEncodedQuery = "\(serverItem)=\(value)"
        return components.url
    }

    /// The server a card's link names; nil for any other link.
    public static func server(in url: URL) -> String? {
        guard url.scheme?.lowercased() == scheme,
              url.host?.lowercased() == host,
              url.path.isEmpty || url.path == "/",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              items.count == 1, items[0].name == serverItem,
              let server = items[0].value, !server.isEmpty, server.utf8.count <= longest
        else {
            return nil
        }
        return server
    }
}
