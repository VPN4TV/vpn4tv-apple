import CryptoKit
import Foundation

/// VPN4TV: the rule-set files of "Russia direct" (Android RuleSetFiles.kt).
/// They ship in Library/RuleSets/, so they are resources of Library.framework
/// (its group is synchronized whole), which the app embeds and every extension
/// loads; the core reads them where they lie (type local, absolute path), so a
/// start needs no network and nothing is copied. The bundle is sealed and
/// replaced whole by an update, and its path changes with every install, which
/// is why the path is looked up at every start and never stored.
///
/// A file is used only when it checks out against the constants generated
/// with it (RussiaDirectLists): the "SRS" signature, a format version the core
/// reads, the size and the sha256. Verified once per process; a later call
/// only checks the sizes again.
enum RuleSetFiles {
    private static let lock = NSLock()
    private static var verifiedSets: RussiaDirect.Sets?

    /// The bundle the files are resources of.
    private final class BundleAnchor {}

    static var bundle: Bundle {
        Bundle(for: BundleAnchor.self)
    }

    /// Paths of the verified files, or nil and why not: then Russian names go
    /// by the built-in suffixes alone.
    static func verified(in bundle: Bundle = RuleSetFiles.bundle) -> (sets: RussiaDirect.Sets?, problem: String?) {
        lock.lock()
        defer { lock.unlock() }
        if let sets = verifiedSets {
            if size(sets.geosite) == RussiaDirectLists.geosite.size, size(sets.geoip) == RussiaDirectLists.geoip.size {
                return (sets, nil)
            }
            verifiedSets = nil
        }
        var problems: [String] = []
        func checked(_ set: RussiaDirectLists.RuleSetFile) -> String? {
            let path = path(of: set, in: bundle)
            if let problem = problem(atPath: path, set) {
                problems.append("\(set.resourceName).\(set.resourceExtension): \(problem)")
                return nil
            }
            return path
        }
        let geosite = checked(RussiaDirectLists.geosite)
        let geoip = checked(RussiaDirectLists.geoip)
        guard let geosite, let geoip else {
            return (nil, problems.joined(separator: "; "))
        }
        let sets = RussiaDirect.Sets(geosite: geosite, geoip: geoip)
        verifiedSets = sets
        return (sets, nil)
    }

    /// The core could not read them: check them again next time.
    static func forget() {
        lock.lock()
        verifiedSets = nil
        lock.unlock()
    }

    private static func path(of set: RussiaDirectLists.RuleSetFile, in bundle: Bundle) -> String? {
        (bundle.url(forResource: set.resourceName, withExtension: set.resourceExtension)
            ?? bundle.url(forResource: set.resourceName, withExtension: set.resourceExtension, subdirectory: "RuleSets"))?.path
    }

    private static func size(_ path: String) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.intValue ?? -1
    }

    /// Why the file at `path` is not `set`, or nil when it is.
    static func problem(atPath path: String?, _ set: RussiaDirectLists.RuleSetFile) -> String? {
        guard let path, FileManager.default.fileExists(atPath: path) else { return "missing" }
        let length = size(path)
        if length != set.size { return "size \(length), expected \(set.size)" }
        guard let bytes = FileManager.default.contents(atPath: path) else { return "unreadable" }
        return problem(bytes, set)
    }

    /// Why `bytes` are not `set`, or nil when they are.
    static func problem(_ bytes: Data, _ set: RussiaDirectLists.RuleSetFile) -> String? {
        if bytes.count != set.size { return "size \(bytes.count), expected \(set.size)" }
        let magic = Array(RussiaDirectLists.srsMagic.utf8)
        guard bytes.count > magic.count, Array(bytes.prefix(magic.count)) == magic else {
            return "no \(RussiaDirectLists.srsMagic) signature"
        }
        let version = bytes[bytes.startIndex + magic.count]
        if version < RussiaDirectLists.srsMinVersion || version > RussiaDirectLists.srsMaxVersion {
            return "format version \(version), the core reads \(RussiaDirectLists.srsMinVersion)...\(RussiaDirectLists.srsMaxVersion)"
        }
        let sha256 = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        if sha256 != set.sha256 { return "sha256 \(sha256.prefix(12))…, expected \(set.sha256.prefix(12))…" }
        return nil
    }
}
