#if !os(tvOS)

    import SwiftUI

    /// VPN4TV: «Оценить в App Store» opens the app's App Store page with its
    /// review form. Upstream asked for the system's review prompt instead, which
    /// the system shows at most three times a year and not at all for someone
    /// who turned such requests off, so the button could do nothing (HIG,
    /// ratings and reviews; StoreKit: not in answer to a button). Settings
    /// shows it only once the app has an App Store id
    /// (AppConfiguration.appStoreID).
    public func RequestReviewButton(appStoreID: String, @ViewBuilder label: @escaping () -> some View) -> some View {
        WriteReviewButton(appStoreID: appStoreID, label: label)
    }

    private struct WriteReviewButton<Label: View>: View {
        @Environment(\.openURL) private var openURL

        let appStoreID: String
        let label: () -> Label

        var body: some View {
            FormButton(action: {
                if let url = URL(string: "https://apps.apple.com/app/id\(appStoreID)?action=write-review") {
                    openURL(url)
                }
            }, label: label)
        }
    }

#endif
