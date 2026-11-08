#if os(iOS)
    import Foundation
    import Library
    import StoreKit
    import SwiftUI

    /// VPN4TV: the system's request to rate VPN4TV (StoreKit's requestReview),
    /// asked by the app itself once the VPN has been of use, never from a
    /// button: StoreKit may show nothing, so not in answer to a tap (StoreKit,
    /// RequestReviewAction). When it may come is VPN4TVReviewSchedule's: after
    /// a Connect on Home that brought the tunnel up, from the fifth one on, on
    /// the third different day at the earliest, at most once per version and
    /// two weeks after the previous request at the soonest; never at launch,
    /// never while the VPN connects (VPN4TVHomeView asks a moment after it is
    /// up). The system itself shows it at most three times a year and never
    /// in TestFlight; a development build shows it every time. iOS 16 and
    /// later (RequestReviewAction); not under the UI tests or in screenshot
    /// mode. Settings keeps its row that opens the App Store's review page
    /// (RequestReviewButton) once the app has an App Store id.
    enum VPN4TVReviewRequest {
        private static var schedule: VPN4TVReviewSchedule {
            VPN4TVReviewSchedule()
        }

        /// A Connect on Home brought the tunnel up.
        static func recordConnect() {
            schedule.recordConnect()
        }

        /// Whether the request may come now.
        static func isDue() -> Bool {
            guard #available(iOS 16.0, *) else { return false }
            guard !VPN4TVAccessibility.underUITests, !Variant.screenshotMode else { return false }
            return schedule.isDue(version: Bundle.main.version)
        }

        /// The request is being made.
        static func recordRequest() {
            schedule.recordRequest(version: Bundle.main.version)
        }
    }

    /// Asks StoreKit for the request each time `trigger` grows (VPN4TVHomeView,
    /// once VPN4TVReviewRequest says it is due). Nothing before iOS 16.
    struct ReviewRequestModifier: ViewModifier {
        let trigger: Int

        func body(content: Content) -> some View {
            if #available(iOS 16.0, *) {
                content.modifier(RequestReviewOnChange(trigger: trigger))
            } else {
                content
            }
        }
    }

    @available(iOS 16.0, *)
    private struct RequestReviewOnChange: ViewModifier {
        @Environment(\.requestReview) private var requestReview
        let trigger: Int

        func body(content: Content) -> some View {
            content.onChangeCompat(of: trigger) { _ in
                requestReview()
            }
        }
    }
#endif
