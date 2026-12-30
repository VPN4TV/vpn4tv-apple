import Foundation

/// VPN4TV: our proxy for Telegram, for those whose Telegram does not open without one: the key comes through the bot,
/// and the add-key screen was the end of the way for them. The server names it in its answer to a poll that brought
/// nothing yet; none of it is in the app: when a proxy gets closed, the next answer names another. Where the key is
/// bought in the store, or Telegram opens by itself, the server names none. As Android TelegramProxy.
public struct TelegramProxy: Equatable, Sendable {
    /// Opens it in the Telegram app of this device.
    public let link: String
    /// The address that has just answered.
    private let server: String

    /// The proxy in `answer`, which came from `url`; nil if there is none. Nothing but a proxy for Telegram: what a
    /// server answers must not open other apps, or other things in this one.
    public init?(answer: [String: Any], url: String) {
        let links = (answer["tg"] as? [Any])?.compactMap { $0 as? String } ?? []
        guard let link = links.first(where: {
            $0.range(of: #"^tg://(?:webproxy|proxy|socks)\?[!-~]+\z"#, options: .regularExpression) != nil
        }) else { return nil }
        self.link = link
        server = url.range(of: "/poll?").map { String(url[..<$0.lowerBound]) } ?? url
    }

    /// The server's page with the same link, for the screen with these ten digits: for the QR on a TV, which has no
    /// Telegram (a phone's camera takes https from a code, not tg), and for a phone without the app. The server shows
    /// the link to a code somebody asks for right now.
    public func page(_ digits: String) -> String { "\(server)/tg?c=\(digits)" }
}
