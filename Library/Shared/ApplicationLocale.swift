import Foundation
import Libbox

public enum ApplicationLocale {
    private static let appleLanguagesKey = "AppleLanguages"

    public static var selectedIdentifier: String? {
        let defaults = UserDefaults.standard
        if let identifier = firstLanguageIdentifier(
            in: defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        ) {
            return identifier
        }
        guard let bundleIdentifier = Bundle.main.bundleIdentifier,
              let applicationDomain = defaults.persistentDomain(forName: bundleIdentifier)
        else {
            return nil
        }
        return firstLanguageIdentifier(in: applicationDomain)
    }

    public static var preferredIdentifier: String {
        if let selectedIdentifier {
            return selectedIdentifier
        }
        if let systemIdentifier = Locale.preferredLanguages.first?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !systemIdentifier.isEmpty
        {
            return systemIdentifier
        }
        return Locale.current.identifier
    }

    public static func setSelectedIdentifier(_ identifier: String?) {
        guard let identifier = identifier?.trimmingCharacters(in: .whitespacesAndNewlines),
              !identifier.isEmpty
        else {
            UserDefaults.standard.removeObject(forKey: appleLanguagesKey)
            return
        }
        UserDefaults.standard.set(
            [Locale.canonicalLanguageIdentifier(from: identifier)],
            forKey: appleLanguagesKey
        )
    }

    public static func apply(_ identifier: String? = nil) throws {
        let requested = (identifier?.trimmingCharacters(in: .whitespacesAndNewlines))
            .flatMap { $0.isEmpty ? nil : $0 } ?? preferredIdentifier
        // VPN4TV: libbox (sing-box) rejects any locale it doesn't ship with a
        // hard error — e.g. a system locale of es-AR aborted tunnel start with
        // "unsupported locale: es-AR". Fall back full-id -> base language ->
        // English so an unsupported system locale never blocks the VPN.
        var candidates = [requested]
        if let base = requested.replacingOccurrences(of: "_", with: "-")
            .split(separator: "-").first.map(String.init), base != requested
        {
            candidates.append(base)
        }
        if !candidates.contains("en") {
            candidates.append("en")
        }
        // Best-effort: libbox only registers non-default locales (essentially
        // zh_CN); en/en_US/es aren't in its registry and Set() returns an error,
        // but the default (en_US) messages are already active. Setting the locale
        // is cosmetic (deprecation strings) and must NEVER block tunnel start, so
        // we try the candidates and swallow failure.
        for candidate in candidates {
            var localeError: NSError?
            LibboxSetLocale(candidate, &localeError)
            if localeError == nil {
                return
            }
        }
    }

    private static func firstLanguageIdentifier(in domain: [String: Any]) -> String? {
        guard let languages = domain[appleLanguagesKey] as? [String],
              let identifier = languages.first?
              .trimmingCharacters(in: .whitespacesAndNewlines),
              !identifier.isEmpty
        else {
            return nil
        }
        return identifier
    }
}
