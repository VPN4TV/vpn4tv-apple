#if os(iOS)
    import SwiftUI

    /// VPN4TV: an empty screen that says what to do next, with the buttons to
    /// do it (HIG, writing: an empty screen guides people to the actions they
    /// can take, with a button or link to do so): the system's
    /// ContentUnavailableView on iOS 17 and later, the same symbol, title,
    /// text and buttons before. The empty log (Connect) and the empty key
    /// list (Add Key, Paste key).
    struct VPN4TVEmptyState<Actions: View>: View {
        private let title: LocalizedStringKey
        private let systemImage: String
        private let description: LocalizedStringKey
        private let actions: Actions

        init(_ title: LocalizedStringKey, systemImage: String, description: LocalizedStringKey, @ViewBuilder actions: () -> Actions) {
            self.title = title
            self.systemImage = systemImage
            self.description = description
            self.actions = actions()
        }

        var body: some View {
            if #available(iOS 17.0, *) {
                ContentUnavailableView {
                    Label(title, systemImage: systemImage)
                } description: {
                    Text(description)
                } actions: {
                    buttons
                }
            } else {
                // In the middle when it fits, scrolling when it does not
                // (large text).
                GeometryReader { proxy in
                    ScrollView {
                        VStack(spacing: 12) {
                            Image(systemName: systemImage)
                                .font(.system(size: 44))
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                            Text(title)
                                .font(.title2.bold())
                                .accessibilityAddTraits(.isHeader)
                            Text(description)
                                .foregroundStyle(.secondary)
                            buttons
                                .padding(.top, 8)
                        }
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                        .padding(24)
                        .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                    }
                }
            }
        }

        /// One under the other, each as wide as its text: the main one
        /// first (the caller's styles).
        private var buttons: some View {
            VStack(spacing: 12) {
                actions
            }
        }
    }
#endif
