import SwiftUI

#if os(tvOS)
    // VPN4TV: every row icon in a box of one width, so the titles of a list
    // start at one line: SF Symbols differ in width («Автоподключение», «Обход
    // локальной сети» stood out by a few points).
    public struct VPN4TVRowLabelStyle: LabelStyle {
        public init() {}

        public func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 20) {
                configuration.icon
                    .frame(width: 44)
                configuration.title
            }
        }
    }
#endif
