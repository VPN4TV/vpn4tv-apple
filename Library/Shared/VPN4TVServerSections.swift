#if os(iOS) || os(macOS)
    import Foundation

    /// VPN4TV: the order of the server list on the iPhone and the iPad, chosen
    /// in the list itself (HIG, settings: task options where the task is).
    public enum VPN4TVServerSort: String, CaseIterable, Sendable {
        /// The countries by name, then the servers by name («DE2» before
        /// «DE10»).
        case name
        /// The fastest first: the countries by their fastest server, then the
        /// servers by delay; a server without one last.
        case latency
    }

    /// VPN4TV: a part of the server list: «Авто (лучший)», a country, or the
    /// servers whose names begin with no country.
    public struct VPN4TVServerSection: Identifiable, Equatable, Sendable {
        public enum Kind: Hashable, Sendable {
            /// «Авто (лучший)», alone at the top, without a heading.
            case auto
            /// The servers of a country (VPN4TVServers.countryCode).
            case country(String)
            /// The servers without a country, last; under the heading «Другие»
            /// when the list has countries, else without one (a key whose
            /// names tell no country: one plain list).
            case other(titled: Bool)
        }

        public let kind: Kind
        public let tags: [String]

        public var id: String {
            switch kind {
            case .auto: "auto"
            case let .country(code): "country-\(code)"
            case .other: "other"
            }
        }
    }

    /// VPN4TV: the server list's order, its sections by country and its
    /// search (VPN4TVServerListView on the iPhone, the iPad and the Mac; the
    /// menu of the Mac's icon by the clock). The names stay whole, the
    /// « · <id>» of the key's account included.
    public enum VPN4TVServerSections {
        /// The servers of `tags` in the order `sort` gives, «Авто (лучший)»
        /// first. `countryName` names a region code (the strings' language).
        public static func order(
            _ tags: [String],
            delays: [String: UInt16],
            sort: VPN4TVServerSort,
            countryName: (String) -> String? = VPN4TVServers.countryName(ofCode:)
        ) -> [String] {
            struct Entry {
                let tag: String
                let country: String?
                let delay: UInt16
            }
            let entries = tags.map { tag in
                Entry(
                    tag: tag,
                    country: VPN4TVServers.countryCode(of: tag).map { countryName($0) ?? $0 },
                    delay: delays[tag] ?? 0
                )
            }
            func byName(_ a: String, _ b: String) -> Bool {
                a.localizedStandardCompare(b) == .orderedAscending
            }
            let sorted = entries.sorted { a, b in
                let aAuto = a.tag == VPN4TVServers.autoTag
                let bAuto = b.tag == VPN4TVServers.autoTag
                if aAuto != bAuto {
                    return aAuto
                }
                switch sort {
                case .name:
                    // The countries' servers before those without one.
                    if (a.country == nil) != (b.country == nil) {
                        return a.country != nil
                    }
                    if let aCountry = a.country, let bCountry = b.country, aCountry != bCountry {
                        return byName(aCountry, bCountry)
                    }
                case .latency:
                    if (a.delay == 0) != (b.delay == 0) {
                        return a.delay != 0
                    }
                    if a.delay != b.delay {
                        return a.delay < b.delay
                    }
                }
                return byName(a.tag, b.tag)
            }
            return sorted.map(\.tag)
        }

        /// The servers of `ordered` (in that order) that `query` finds (a
        /// name, a country, «Авто»; VPN4TVServers.matches), in sections:
        /// «Авто (лучший)», then the countries in the order their first server
        /// comes, then the servers without a country.
        public static func sections(_ ordered: [String], query: String) -> [VPN4TVServerSection] {
            let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
            var auto: [String] = []
            var countries: [String] = []
            var servers: [String: [String]] = [:]
            var others: [String] = []
            var hasCountries = false
            for tag in ordered {
                let code = tag == VPN4TVServers.autoTag ? nil : VPN4TVServers.countryCode(of: tag)
                if code != nil {
                    hasCountries = true
                }
                guard search.isEmpty || VPN4TVServers.matches(tag, query: search) else {
                    continue
                }
                if tag == VPN4TVServers.autoTag {
                    auto.append(tag)
                } else if let code {
                    if servers[code] == nil {
                        countries.append(code)
                    }
                    servers[code, default: []].append(tag)
                } else {
                    others.append(tag)
                }
            }
            var result: [VPN4TVServerSection] = []
            if !auto.isEmpty {
                result.append(VPN4TVServerSection(kind: .auto, tags: auto))
            }
            for code in countries {
                result.append(VPN4TVServerSection(kind: .country(code), tags: servers[code] ?? []))
            }
            if !others.isEmpty {
                result.append(VPN4TVServerSection(kind: .other(titled: hasCountries), tags: others))
            }
            return result
        }

        /// The servers for a menu, by name: a key of one country, or whose
        /// names tell none, stays one plain list; a submenu would only be one
        /// more step there.
        public static func menu(
            _ tags: [String],
            countryName: (String) -> String? = VPN4TVServers.countryName(ofCode:)
        ) -> [VPN4TVServerSection] {
            let sections = sections(order(tags, delays: [:], sort: .name, countryName: countryName), query: "")
            let lists = sections.filter { $0.kind != .auto }
            guard lists.count == 1 else {
                return sections
            }
            return sections.filter { $0.kind == .auto } + [VPN4TVServerSection(kind: .other(titled: false), tags: lists[0].tags)]
        }

        /// The one of `tags` that answers fastest, by the delays known now; the
        /// first one while none has a delay.
        public static func fastest(_ tags: [String], delays: [String: UInt16]) -> String? {
            tags.filter { delays[$0, default: 0] > 0 }.min { delays[$0, default: 0] < delays[$1, default: 0] } ?? tags.first
        }
    }
#endif
