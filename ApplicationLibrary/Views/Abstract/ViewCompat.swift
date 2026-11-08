import SwiftUI

public extension View {
    func onChangeCompat(of value: some Equatable, _ action: @escaping () -> Void) -> some View {
        onChange(of: value) { _ in
            action()
        }
    }

    func onChangeCompat<V: Equatable>(of value: V, _ action: @escaping (_ newValue: V) -> Void) -> some View {
        onChange(of: value, perform: action)
    }
}

public extension View {
    /// VPN4TV: Return presses this button from a hardware keyboard on the
    /// iPad and the iPhone (HIG, keyboards: the default button takes Return):
    /// Continue, Save, Add, Create. The Mac gives a sheet's confirming button
    /// Return itself; the TV has no keyboard shortcuts.
    @ViewBuilder
    func vpn4tvReturnKey() -> some View {
        #if os(iOS)
            keyboardShortcut(.defaultAction)
        #else
            self
        #endif
    }
}
