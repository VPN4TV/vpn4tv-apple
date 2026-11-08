#if os(iOS) || os(macOS)
    import AppIntents
    import Foundation

    // VPN4TV: keys and servers as App Intents entities, for Siri, the Shortcuts
    // app, the suggestions the app donates (VPN4TVIntentDonations) and the
    // annotations of the key and server rows (Siri AI, iOS 18.4 and later). In
    // this library, not in the intents extension, so the app can name them too;
    // only the extension registers them (IntentsExtensionPackage includes
    // VPN4TVIntentsPackage), so the system runs their queries there, never in
    // the app.

    /// A key (a profile of this device's database).
    @available(iOS 16.0, macOS 13.0, *)
    public struct KeyEntity: AppEntity {
        public static var typeDisplayRepresentation: TypeDisplayRepresentation = "Key"
        public static var defaultQuery = KeyEntityQuery()

        /// The profile's row id: stable while the key exists. A deleted key's
        /// donations go with it (VPN4TVIntentDonations.keyDeleted), as a new
        /// key may get its id.
        public let id: Int
        public let name: String

        public init(id: Int, name: String) {
            self.id = id
            self.name = name
        }

        public init(_ profile: Profile) {
            id = Int(profile.mustID)
            name = profile.name
        }

        public var displayRepresentation: DisplayRepresentation {
            DisplayRepresentation(title: "\(name)")
        }
    }

    @available(iOS 16.0, macOS 13.0, *)
    public struct KeyEntityQuery: EntityStringQuery {
        public init() {}

        public func entities(for identifiers: [Int]) async throws -> [KeyEntity] {
            let profiles = try await ProfileManager.list()
            return identifiers.compactMap { id in
                profiles.first { $0.id == Int64(id) }.map(KeyEntity.init)
            }
        }

        public func entities(matching string: String) async throws -> [KeyEntity] {
            let query = string.trimmingCharacters(in: .whitespacesAndNewlines)
            let keys = try await suggestedEntities()
            guard !query.isEmpty else { return keys }
            return keys.filter { $0.name.localizedStandardContains(query) }
        }

        public func suggestedEntities() async throws -> [KeyEntity] {
            try await ProfileManager.list().map(KeyEntity.init)
        }
    }

    /// A server of the current key, by its name in the key: what the server
    /// list shows, with its « · <id>» tail, and "auto" for «Авто (лучший)».
    /// The name is the whole entity, so a saved shortcut keeps its server
    /// whatever the key holds now; one the current key no longer has is
    /// reported when the shortcut runs (ConnectServerIntent).
    @available(iOS 16.0, macOS 13.0, *)
    public struct ServerEntity: AppEntity {
        public static var typeDisplayRepresentation: TypeDisplayRepresentation = "Server"
        public static var defaultQuery = ServerEntityQuery()

        public let id: String

        public init(tag: String) {
            id = tag
        }

        /// «Авто (лучший)»: the urltest group, the server it finds best.
        public static var auto: ServerEntity {
            ServerEntity(tag: VPN4TVServers.autoTag)
        }

        public var isAuto: Bool {
            id == VPN4TVServers.autoTag
        }

        /// The country of the usual two-letter prefix («FR10T» — Франция), in
        /// the language of the strings, for the voice: «Подключи к Франции».
        public var country: String? {
            VPN4TVServers.countryName(of: id)
        }

        public var displayRepresentation: DisplayRepresentation {
            if isAuto {
                if #available(iOS 17.0, macOS 14.0, *) {
                    return DisplayRepresentation(title: "Auto (Best)", synonyms: ["Auto", "Best server"])
                }
                return DisplayRepresentation(title: "Auto (Best)")
            }
            // The whole name, its tail included (as in the app); the country
            // under it and as a synonym, which Siri matches by voice.
            guard let country else {
                return DisplayRepresentation(title: "\(id)")
            }
            if #available(iOS 17.0, macOS 14.0, *) {
                return DisplayRepresentation(title: "\(id)", subtitle: "\(country)", synonyms: ["\(country)"])
            }
            return DisplayRepresentation(title: "\(id)", subtitle: "\(country)")
        }
    }

    @available(iOS 16.0, macOS 13.0, *)
    public struct ServerEntityQuery: EntityStringQuery {
        public init() {}

        /// A server's name is its id: every one resolves, also one the
        /// current key no longer has (ConnectServerIntent says so).
        public func entities(for identifiers: [String]) async throws -> [ServerEntity] {
            identifiers.map(ServerEntity.init)
        }

        /// «Авто (лучший)» and the server chosen last first, then the rest of
        /// the current key's servers in the key's order.
        public func suggestedEntities() async throws -> [ServerEntity] {
            guard let key = try? await VPN4TVServers.currentKey(),
                  let list = await VPN4TVServers.list(of: key)
            else {
                return []
            }
            return VPN4TVServers.suggestions(list).map(ServerEntity.init)
        }

        /// By the server's name, its country (also in English and in another
        /// grammatical case: «Франции», «Германию») or «Авто».
        public func entities(matching string: String) async throws -> [ServerEntity] {
            let servers = try await suggestedEntities()
            let query = string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return servers }
            return servers.filter { VPN4TVServers.matches($0.id, query: query) }
        }
    }

    /// The servers of a key as its config holds them, the server chosen last,
    /// the country names, and the switch to a server.
    public enum VPN4TVServers {
        /// The urltest group's tag in the "select" selector (ConfigGenerator).
        public static let autoTag = "auto"

        public struct List: Sendable {
            /// The selector Home switches servers with.
            public let group: String
            /// Its members in the key's order, "auto" among them when the key
            /// has it.
            public let tags: [String]
        }

        /// The key a server command runs with: the current one, else the first
        /// (as Home).
        public static func currentKey() async throws -> Profile? {
            let profiles = try await ProfileManager.list()
            let selectedID = await SharedPreferences.selectedProfileID.get()
            return profiles.first { $0.id == selectedID } ?? profiles.first
        }

        /// The servers of a key: the members of the selector Home switches with
        /// ("select", else the first selector), from the key's config, so they
        /// are known while the VPN is off too.
        public static func list(of profile: Profile) async -> List? {
            guard let content = try? await profile.readAsync() else {
                return nil
            }
            return list(fromConfig: content)
        }

        static func list(fromConfig content: String) -> List? {
            guard let data = content.data(using: .utf8),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let outbounds = root["outbounds"] as? [[String: Any]]
            else {
                return nil
            }
            let selectors = outbounds.filter { $0["type"] as? String == "selector" }
            guard let selector = selectors.first(where: { $0["tag"] as? String == "select" }) ?? selectors.first,
                  let group = selector["tag"] as? String,
                  let members = selector["outbounds"] as? [String]
            else {
                return nil
            }
            return List(group: group, tags: members)
        }

        /// The server chosen last for the current key, as the app last saw the
        /// tunnel use it or a command switched it (VPN4TVWidgetState): nil on
        /// the Mac, which keeps no such record.
        public static func lastChosen() -> String? {
            VPN4TVWidgetState.currentServer()?.selected
        }

        /// What Siri offers when no server was named: «Авто (лучший)», when
        /// the key has it, and the server chosen last, when it is another.
        public static func defaultChoices(_ list: List) -> [String] {
            var result: [String] = []
            if list.tags.contains(autoTag) {
                result.append(autoTag)
            }
            if let last = lastChosen(), last != autoTag, list.tags.contains(last) {
                result.append(last)
            }
            return result
        }

        /// The default choices first, then the others in the key's order.
        static func suggestions(_ list: List) -> [String] {
            let first = defaultChoices(list)
            return first + list.tags.filter { !first.contains($0) }
        }

        // MARK: - countries

        /// The region of a name's usual prefix: a flag, or two capital Latin
        /// letters before a digit, a space, a dash, a dot or nothing («FR10T»,
        /// «US39MO», «DE-1»), when they are a region code.
        public static func countryCode(of name: String) -> String? {
            let scalars = Array(name.unicodeScalars)
            guard scalars.count >= 2 else { return nil }
            if let first = regionalIndicator(scalars[0]), let second = regionalIndicator(scalars[1]) {
                return isRegion(first + second) ? first + second : nil
            }
            guard isCapitalLatin(scalars[0]), isCapitalLatin(scalars[1]) else { return nil }
            if scalars.count > 2, CharacterSet.letters.contains(scalars[2]) {
                return nil
            }
            let code = String(String.UnicodeScalarView(scalars[0 ..< 2]))
            return isRegion(code) ? code : nil
        }

        /// The country of a server's name in the language the strings show
        /// in (the extension's or the app's), nil without a known prefix.
        public static func countryName(of name: String) -> String? {
            guard name != autoTag, let code = countryCode(of: name) else { return nil }
            return countryName(ofCode: code)
        }

        /// A region code's country in the language the strings show in.
        public static func countryName(ofCode code: String) -> String? {
            Locale(identifier: stringsLanguage).localizedString(forRegionCode: code)
        }

        /// A region code's flag (its two regional indicator symbols), for the
        /// eye: the server list's sections.
        public static func flag(ofCode code: String) -> String {
            var scalars = String.UnicodeScalarView()
            for letter in code.uppercased().unicodeScalars {
                guard isCapitalLatin(letter), let indicator = Unicode.Scalar(0x1F1E6 + letter.value - 65) else {
                    return ""
                }
                scalars.append(indicator)
            }
            return String(scalars)
        }

        private static var stringsLanguage: String {
            Bundle.main.preferredLocalizations.first ?? Locale.current.identifier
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

        private static func isRegion(_ code: String) -> Bool {
            if #available(iOS 16.0, macOS 13.0, *) {
                return Locale.Region.isoRegions.contains(Locale.Region(code))
            }
            // VPN4TV: iOS 15, for the server list's countries.
            return NSLocale.isoCountryCodes.contains(code)
        }

        /// A name, a country (in the strings' language or in English, also
        /// in another case: the query less its last two letters begins the
        /// name) or «Авто» matches.
        public static func matches(_ tag: String, query: String) -> Bool {
            var names = [tag]
            if tag == autoTag {
                names += [String(localized: "Auto (Best)"), String(localized: "Auto"), "Auto"]
            } else if let code = countryCode(of: tag) {
                names += [stringsLanguage, "en"].compactMap {
                    Locale(identifier: $0).localizedString(forRegionCode: code)
                }
            }
            let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
            for name in names {
                if name.range(of: query, options: options) != nil {
                    return true
                }
                if query.count >= 5 {
                    let stem = String(query.dropLast(2))
                    if name.range(of: stem, options: options.union(.anchored)) != nil {
                        return true
                    }
                }
            }
            return false
        }
    }
#endif
