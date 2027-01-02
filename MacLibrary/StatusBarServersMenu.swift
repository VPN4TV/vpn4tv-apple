import AppKit
import Library

/// VPN4TV: the servers in the menu of the icon by the clock, as the program for
/// Windows has them: «Авто», then the countries, each with its servers in a
/// submenu whose first line takes the fastest of them. While the servers are
/// the same ones only their delays and ticks change: a menu that is open does
/// not move under the pointer.
@MainActor
final class StatusBarServersMenu: NSObject {
    private struct Country {
        let section: VPN4TVServerSection
        let name: String
        let item: NSMenuItem
        let fastest: NSMenuItem
    }

    /// A line of a menu: the name on the left, the delay on the right.
    private typealias Line = (item: NSMenuItem, name: String, delay: UInt16)

    private let choose: (String) -> Void
    private var tags: [String] = []
    private var delays: [String: UInt16] = [:]
    /// The servers beside the countries: «Авто» and those alone in theirs.
    private var alone: [String] = []
    private var servers: [String: NSMenuItem] = [:]
    private var countries: [Country] = []

    init(choose: @escaping (String) -> Void) {
        self.choose = choose
    }

    func forget() {
        tags = []
        delays = [:]
        alone = []
        servers = [:]
        countries = []
    }

    /// The servers anew, at the end of `menu`.
    func build(in menu: NSMenu, tags: [String], delays: [String: UInt16], selected: String) {
        forget()
        self.tags = tags
        for section in VPN4TVServerSections.menu(tags) {
            guard let name = Self.name(of: section), section.tags.count > 1 else {
                alone += section.tags
                section.tags.forEach { menu.addItem(line(for: $0)) }
                continue
            }
            let country = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            let fastest = NSMenuItem(title: "", action: #selector(chooseFastest(_:)), keyEquivalent: "")
            fastest.target = self
            fastest.representedObject = section.tags
            let list = NSMenu()
            list.addItem(fastest)
            list.addItem(.separator())
            section.tags.forEach { list.addItem(line(for: $0)) }
            country.submenu = list
            menu.addItem(country)
            countries.append(Country(section: section, name: name, item: country, fastest: fastest))
        }
        show(delays: delays, selected: selected)
    }

    /// The delays and the tick of the same servers; false when they are others
    /// and the menu has to be built anew.
    func update(tags: [String], delays: [String: UInt16], selected: String) -> Bool {
        guard !tags.isEmpty, tags == self.tags else { return false }
        show(delays: delays, selected: selected)
        return true
    }

    private func line(for tag: String) -> NSMenuItem {
        let item = NSMenuItem(title: Self.name(of: tag), action: #selector(chooseServer(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = tag
        servers[tag] = item
        return item
    }

    private func show(delays: [String: UInt16], selected: String) {
        self.delays = delays
        for (tag, item) in servers {
            item.state = tag == selected ? .on : .off
        }
        func line(_ tag: String) -> Line? {
            servers[tag].map { ($0, Self.name(of: tag), delays[tag] ?? 0) }
        }
        var first: [Line] = alone.compactMap(line)
        for country in countries {
            let isIn = country.section.tags.contains(selected)
            let best = VPN4TVServerSections.fastest(country.section.tags, delays: delays).flatMap { delays[$0] } ?? 0
            country.item.state = isIn ? .on : .off
            // The delay of the server in force, where the country has it.
            first.append((country.item, country.name, isIn ? delays[selected] ?? 0 : best))
            Self.lay([(country.fastest, String(localized: "The fastest"), best)] + country.section.tags.compactMap(line))
        }
        Self.lay(first)
    }

    @objc private func chooseServer(_ sender: NSMenuItem) {
        (sender.representedObject as? String).map(choose)
    }

    @objc private func chooseFastest(_ sender: NSMenuItem) {
        (sender.representedObject as? [String]).flatMap { VPN4TVServerSections.fastest($0, delays: delays) }.map(choose)
    }

    /// The automatic choice by what it does, not its tag, as in the window.
    private static func name(of tag: String) -> String {
        tag == VPN4TVServers.autoTag ? String(localized: "Auto (Best)") : tag
    }

    /// Nil where the servers stand in the menu itself.
    private static func name(of section: VPN4TVServerSection) -> String? {
        switch section.kind {
        case .auto, .other(titled: false): nil
        case let .country(code): "\(VPN4TVServers.flag(ofCode: code)) \(VPN4TVServers.countryName(ofCode: code) ?? code)"
        case .other(titled: true): String(localized: "Other")
        }
    }

    /// The delays in a column of their own at the right edge of the longest name.
    private static func lay(_ lines: [Line]) {
        let font = NSFont.menuFont(ofSize: 0)
        func width(_ text: String) -> CGFloat {
            (text as NSString).size(withAttributes: [.font: font]).width
        }
        let texts = lines.map { $0.delay > 0 ? "\($0.delay) " + String(localized: "ms") : "" }
        let style = NSMutableParagraphStyle()
        style.tabStops = [NSTextTab(
            textAlignment: .right,
            location: (lines.map { width($0.name) }.max() ?? 0) + 20 + (texts.map(width).max() ?? 0)
        )]
        for (line, text) in zip(lines, texts) {
            let title = NSMutableAttributedString(string: "\(line.name)\t", attributes: [.font: font, .paragraphStyle: style])
            title.append(NSAttributedString(string: text, attributes: [
                .font: font, .paragraphStyle: style, .foregroundColor: NSColor.delayColor(for: line.delay),
            ]))
            line.item.attributedTitle = title
        }
    }
}
