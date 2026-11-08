#if os(iOS)
    import SwiftUI
    import UIKit

    /// VPN4TV: the outcome of what the person did, felt as well as seen, for
    /// whoever has looked away from the screen (HIG, playing haptics: the
    /// system's notification and selection patterns, not overused): success
    /// when Connect brought the VPN up and when a key was added, error when
    /// either failed, selection when another server or key is chosen. Never
    /// for what happens by itself (on-demand, a reconnect, a refresh).
    /// SwiftUI's sensoryFeedback on iOS 17 and later, UIKit's feedback
    /// generators before; the system's own switch (Settings › Sounds &
    /// Haptics) silences both, and the iPad, which has no haptics, feels none.
    public enum VPN4TVHaptic: Equatable {
        case success
        case error
        case selection
    }

    /// What a view asks for: it changes with every haptic played, the same one
    /// twice in a row included (vpn4tvHaptics).
    public struct VPN4TVHapticTrigger: Equatable {
        public private(set) var haptic: VPN4TVHaptic?
        private var count = 0

        public init() {}

        public mutating func play(_ haptic: VPN4TVHaptic) {
            self.haptic = haptic
            count &+= 1
        }
    }

    public extension View {
        /// Plays the haptic `trigger` asks for each time it changes.
        func vpn4tvHaptics(_ trigger: VPN4TVHapticTrigger) -> some View {
            modifier(VPN4TVHapticModifier(trigger: trigger))
        }
    }

    private struct VPN4TVHapticModifier: ViewModifier {
        let trigger: VPN4TVHapticTrigger

        func body(content: Content) -> some View {
            if #available(iOS 17.0, *) {
                content.sensoryFeedback(trigger: trigger) { _, new in
                    switch new.haptic {
                    case .success: return .success
                    case .error: return .error
                    case .selection: return .selection
                    case nil: return nil
                    }
                }
            } else {
                content.onChangeCompat(of: trigger) { new in
                    switch new.haptic {
                    case .success:
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                    case .error:
                        UINotificationFeedbackGenerator().notificationOccurred(.error)
                    case .selection:
                        UISelectionFeedbackGenerator().selectionChanged()
                    case nil:
                        break
                    }
                }
            }
        }
    }
#endif
