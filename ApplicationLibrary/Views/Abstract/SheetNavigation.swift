import SwiftUI

/// VPN4TV: the way out of a sheet that has nothing to confirm (Servers, Keys,
/// Add key: a choice there applies at once), at the leading edge of its bar
/// (`ToolbarItem(placement: .cancellationAction)`): on iOS 26 and later the
/// system's close button, an × that reads «Закрыть» and keeps its title for the
/// iPhone Duo's vertical bar; before, an × titled «Закрыть». «Готово» belongs
/// only where it confirms something (HIG, sheets and toolbars). The Mac keeps a
/// text button, as its sheets have.
public struct SheetCloseButton: View {
    private let action: () -> Void

    public init(action: @escaping () -> Void) {
        self.action = action
    }

    public var body: some View {
        closeButton
            .accessibilityIdentifier("vpn4tv.sheetClose")
    }

    @ViewBuilder private var closeButton: some View {
        #if os(iOS)
            if #available(iOS 26.0, *) {
                Button(role: .close, action: action)
            } else {
                Button(action: action) {
                    Label("Close", systemImage: "xmark")
                }
            }
        #else
            Button("Close", action: action)
        #endif
    }
}

#if os(iOS) || os(tvOS)
    public extension View {
        /// VPN4TV: a screen pushed inside the sheet's (or cover's) own
        /// navigation from a binding, instead of a second sheet over it (HIG,
        /// sheets: one sheet at a time). NavigationStackCompat is a
        /// NavigationStack from iOS 17 and on tvOS, a NavigationView before
        /// iOS 17, where only a NavigationLink pushes.
        @ViewBuilder
        func pushDestination<Item: Hashable, Destination: View>(
            item: Binding<Item?>,
            @ViewBuilder destination: @escaping (Item) -> Destination
        ) -> some View {
            #if os(tvOS)
                navigationDestination(item: item, destination: destination)
            #else
                if #available(iOS 17.0, *) {
                    navigationDestination(item: item, destination: destination)
                } else {
                    background(
                        NavigationLink(
                            isActive: Binding(
                                get: { item.wrappedValue != nil },
                                set: { if !$0 { item.wrappedValue = nil } }
                            ),
                            destination: {
                                if let value = item.wrappedValue {
                                    destination(value)
                                }
                            },
                            label: { EmptyView() }
                        )
                        .hidden()
                    )
                }
            #endif
        }

        /// The same for a screen without an item (a new entry).
        @ViewBuilder
        func pushDestination<Destination: View>(
            isPresented: Binding<Bool>,
            @ViewBuilder destination: @escaping () -> Destination
        ) -> some View {
            #if os(tvOS)
                navigationDestination(isPresented: isPresented, destination: destination)
            #else
                if #available(iOS 17.0, *) {
                    navigationDestination(isPresented: isPresented, destination: destination)
                } else {
                    background(
                        NavigationLink(
                            isActive: isPresented,
                            destination: destination,
                            label: { EmptyView() }
                        )
                        .hidden()
                    )
                }
            #endif
        }
    }
#endif
