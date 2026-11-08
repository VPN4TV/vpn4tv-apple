#if os(iOS)
    import AppIntents
    import Foundation
    import Library
    import SwiftUI

    /// VPN4TV: when Home shows the Siri tip (HIG, App Shortcuts: make them
    /// discoverable; show tips occasionally, when people do the action
    /// themselves): once, from the second connect with Connect on Home. Shown
    /// counts, not connects: from the moment it first appears it stays until
    /// the app goes to the background, and never comes back, also when that
    /// connection lasts a week. It goes at once for good when closed.
    enum VPN4TVSiriTip {
        static let connectsKey = "vpn4tv.siriTip.manualConnects"
        static let closedKey = "vpn4tv.siriTip.closed"
        /// It has appeared once.
        static let shownKey = "vpn4tv.siriTip.shown"
        private static let first = 2

        /// Connect on Home brought the tunnel up.
        static func recordManualConnect() {
            let defaults = UserDefaults.standard
            let count = defaults.integer(forKey: connectsKey)
            if count < first {
                defaults.set(count + 1, forKey: connectsKey)
            }
        }

        /// `showing`: it is on screen since it first appeared, and the app
        /// has not gone to the background since.
        static func isDue(connects: Int, closed: Bool, shown: Bool, showing: Bool) -> Bool {
            !closed && connects >= first && (!shown || showing)
        }
    }

    /// The system's tip under the connection on Home: «Скажите: „Включи
    /// VPN4TV“» (Start's first phrase, IntentsExtension/Intents.swift), with
    /// its own close button. iOS 16 and later.
    struct SiriStartTip: View {
        @Environment(\.scenePhase) private var scenePhase
        @AppStorage(VPN4TVSiriTip.connectsKey) private var connects = 0
        @AppStorage(VPN4TVSiriTip.closedKey) private var closed = false
        @AppStorage(VPN4TVSiriTip.shownKey) private var shown = false
        /// This showing, from its first appearance until the app goes to the
        /// background.
        @State private var showing = false

        var body: some View {
            if #available(iOS 16.0, *) {
                if due {
                    SiriTipView(intent: StartServiceIntent(), isVisible: visible)
                        .siriTipViewStyle(.automatic)
                        .onAppear {
                            showing = true
                            shown = true
                        }
                        .onChangeCompat(of: scenePhase) { phase in
                            if phase == .background {
                                showing = false
                            }
                        }
                }
            }
        }

        private var due: Bool {
            VPN4TVSiriTip.isDue(connects: connects, closed: closed, shown: shown, showing: showing)
        }

        private var visible: Binding<Bool> {
            Binding {
                due
            } set: { visible in
                if !visible {
                    closed = true
                }
            }
        }
    }
#endif
