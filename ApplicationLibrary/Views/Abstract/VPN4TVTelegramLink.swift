#if !os(tvOS)
    import SwiftUI

    public extension OpenURLAction {
        /// VPN4TV: a Telegram chat or channel by its name (vpn4tv_support,
        /// VPN4TV): the Telegram app, else t.me in the browser, as a tg://
        /// link with no app to take it did nothing. Settings › About and the
        /// code after Send to support (DiagnosticsView) open support this way.
        @MainActor
        func telegram(_ domain: String) {
            guard let app = URL(string: "tg://resolve?domain=\(domain)") else { return }
            self(app) { accepted in
                if !accepted, let web = URL(string: "https://t.me/\(domain)") {
                    self(web)
                }
            }
        }
    }
#endif
