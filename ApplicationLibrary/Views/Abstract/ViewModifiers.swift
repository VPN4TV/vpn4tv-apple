import SwiftUI

public struct PlatformSheetSize {
    let minWidth: CGFloat
    let minHeight: CGFloat
    /// VPN4TV: the iPad's sheet takes this size too (iOS 18), instead of the
    /// system's own, which is narrower. A phone's sheet has none.
    let isSizedOnPad: Bool

    public init(minWidth: CGFloat, minHeight: CGFloat, isSizedOnPad: Bool = false) {
        self.minWidth = minWidth
        self.minHeight = minHeight
        self.isSizedOnPad = isSizedOnPad
    }

    public static let `default` = PlatformSheetSize(minWidth: 500, minHeight: 400)
    public static let small = PlatformSheetSize(minWidth: 400, minHeight: 300)
}

public extension View {
    func platformSheet(
        isPresented: Binding<Bool>,
        size: PlatformSheetSize = .default,
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> some View
    ) -> some View {
        modifier(PlatformSheetModifier(isPresented: isPresented, size: size, onDismiss: onDismiss, content: content))
    }

    func platformSheet<Item: Identifiable>(
        item: Binding<Item?>,
        size: PlatformSheetSize = .default,
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping (Item) -> some View
    ) -> some View {
        modifier(PlatformSheetItemModifier(item: item, size: size, onDismiss: onDismiss, content: content))
    }
}

private struct PlatformSheetModifier<SheetContent: View>: ViewModifier {
    @Binding var isPresented: Bool
    let size: PlatformSheetSize
    let onDismiss: (() -> Void)?
    @ViewBuilder let content: () -> SheetContent

    func body(content: Content) -> some View {
        #if os(iOS)
            content.sheet(isPresented: $isPresented, onDismiss: onDismiss) {
                NavigationStackCompat {
                    self.content()
                }
                .sizedOnPad(size)
            }
        #elseif os(macOS)
            content.sheet(isPresented: $isPresented, onDismiss: onDismiss) {
                NavigationStackCompat {
                    self.content()
                }
                .frame(minWidth: size.minWidth, minHeight: size.minHeight)
            }
        #elseif os(tvOS)
            content.fullScreenCover(isPresented: $isPresented, onDismiss: onDismiss) {
                NavigationStackCompat {
                    self.content()
                }
                .tvCoverBackground()
            }
        #endif
    }
}

private struct PlatformSheetItemModifier<Item: Identifiable, SheetContent: View>: ViewModifier {
    @Binding var item: Item?
    let size: PlatformSheetSize
    let onDismiss: (() -> Void)?
    @ViewBuilder let content: (Item) -> SheetContent

    func body(content: Content) -> some View {
        #if os(iOS)
            content.sheet(item: $item, onDismiss: onDismiss) { item in
                NavigationStackCompat {
                    self.content(item)
                }
                .sizedOnPad(size)
            }
        #elseif os(macOS)
            content.sheet(item: $item, onDismiss: onDismiss) { item in
                NavigationStackCompat {
                    self.content(item)
                }
                .frame(minWidth: size.minWidth, minHeight: size.minHeight)
            }
        #elseif os(tvOS)
            content.fullScreenCover(item: $item, onDismiss: onDismiss) { item in
                NavigationStackCompat {
                    self.content(item)
                }
                .tvCoverBackground()
            }
        #endif
    }
}

#if os(iOS)
    private extension View {
        @ViewBuilder
        func sizedOnPad(_ size: PlatformSheetSize) -> some View {
            if #available(iOS 18.0, *), size.isSizedOnPad {
                presentationSizing(SheetSizing(size: CGSize(width: size.minWidth, height: size.minHeight)))
            } else {
                self
            }
        }
    }

    @available(iOS 18.0, *)
    private struct SheetSizing: PresentationSizing {
        let size: CGSize

        func proposedSize(for _: PresentationSizingRoot, context _: PresentationSizingContext) -> ProposedViewSize {
            ProposedViewSize(size)
        }
    }
#endif

#if os(tvOS)
    private extension View {
        // VPN4TV: since tvOS 26 a full-screen cover is see-through glass, and the
        // screen under it (the home's title, status and buttons) showed through
        // the onboarding's text. The thick material blurs it away and a 35% dim
        // keeps text readable on any content (HIG, materials › Liquid Glass);
        // the covers then look like the tabs' blurred backdrop, not a black hole.
        func tvCoverBackground() -> some View {
            background {
                ZStack {
                    Rectangle().fill(.thickMaterial)
                    Color(uiColor: UIColor { $0.userInterfaceStyle == .light ? .white : .black }).opacity(0.35)
                }
                .ignoresSafeArea()
            }
        }
    }
#endif

public extension View {
    @ViewBuilder
    func presentationDetentsIfAvailable() -> some View {
        #if os(iOS) || os(tvOS)
            if #available(iOS 16.0, tvOS 17.0, *) {
                presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            } else {
                self
            }
        #else
            self
        #endif
    }

    #if os(iOS) || os(tvOS)
        @available(iOS 16.0, tvOS 17.0, *)
        @ViewBuilder
        func presentationDetentsIfAvailable(_ detents: PresentationDetent...) -> some View {
            let detentSet: Set<PresentationDetent> = detents.isEmpty ? [.large] : Set(detents)
            presentationDetents(detentSet)
                .presentationDragIndicator(.visible)
        }
    #endif

    @ViewBuilder
    func actionButtonStyle() -> some View {
        #if os(tvOS)
            ActionButtonWrapper { self }
        #else
            if #available(iOS 26.0, macOS 26.0, *) {
                frame(width: 44, height: 32)
                    .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 8))
            } else {
                frame(width: 44, height: 32)
                    .background(Color.secondary.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        #endif
    }
}

#if os(tvOS)
    private struct ActionButtonWrapper<Content: View>: View {
        @Environment(\.isFocused) private var isFocused
        let content: () -> Content

        var body: some View {
            content()
                .frame(width: 70, height: 48)
                .background(isFocused ? Color.secondary.opacity(0.3) : Color.secondary.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .focusEffectDisabled()
        }
    }
#endif

public struct ActionIconButton: View {
    let systemImage: String
    let action: () -> Void

    public init(_ systemImage: String, action: @escaping () -> Void) {
        self.systemImage = systemImage
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12))
            #if !os(tvOS)
                .frame(width: 44, height: 32)
                .background(Color.secondary.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            #endif
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #if os(tvOS)
            .actionButtonStyle()
        #endif
    }
}

public extension View {
    func cardStyle() -> some View {
        modifier(CardStyleModifier())
    }

    /// VPN4TV: a card on a grouped background, as a section of the system's
    /// grouped lists; on the TV and the Mac with an edge, where the background
    /// alone would not show it.
    func vpn4tvCard(radius: CGFloat = 14) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        #if os(iOS)
            return background(Color(uiColor: .secondarySystemGroupedBackground), in: shape)
        #elseif os(macOS)
            return background(Color(nsColor: .controlBackgroundColor), in: shape)
                .overlay(shape.strokeBorder(Color(nsColor: .separatorColor)))
        #else
            return background(Color.primary.opacity(0.1), in: shape)
        #endif
    }

    /// VPN4TV: a page that fits does not move under a finger (iOS 16.4).
    @ViewBuilder
    func vpn4tvBouncesWhenNeeded() -> some View {
        if #available(iOS 16.4, macOS 13.3, tvOS 16.4, *) {
            scrollBounceBehavior(.basedOnSize)
        } else {
            self
        }
    }

    #if !os(tvOS)
        /// VPN4TV: a popover stays one on a phone, where it became a second
        /// sheet over the first (HIG, sheets: one at a time).
        @ViewBuilder
        func vpn4tvStaysPopover() -> some View {
            if #available(iOS 16.4, macOS 13.3, *) {
                presentationCompactAdaptation(.popover)
            } else {
                self
            }
        }
    #endif
}

private struct CardStyleModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if #available(iOS 26.0, macOS 26.0, tvOS 26.0, *) {
            content
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 16))
        } else {
            content
                .background(backgroundColor)
                .cornerRadius(16)
        }
    }

    private var backgroundColor: Color {
        #if os(iOS)
            return Color(uiColor: .secondarySystemGroupedBackground)
        #elseif os(macOS)
            return Color(nsColor: .textBackgroundColor)
        #elseif os(tvOS)
            switch colorScheme {
            case .dark:
                return Color(uiColor: .black)
            default:
                return Color(uiColor: .white)
            }
        #else
            return Color.clear
        #endif
    }
}
