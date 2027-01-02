import Library
import SwiftUI
#if os(macOS)
    import AppKit
#endif

/// VPN4TV: something to know beside the connection itself: what keeps the VPN
/// from working though the app is well. One at a time, the gravest first, over
/// Connect on Home. As the Android app and the program for Windows have them.
enum HomeNotice: Equatable {
    case wrongDate(String)
    case otherVPN(String)
    /// Of the key with this number (LeftOutServers).
    case serverLeftOut(Int64)

    /// `closed`: the other VPNs the person knows about already.
    static func find(connected: Bool, profileID: Int64?, closed: Set<String>) -> HomeNotice? {
        if DeviceDate.isWrong() {
            // «1 января 2020 г.» ends with a point, and so does the sentence.
            let date = Date().formatted(date: .long, time: .omitted)
            return .wrongDate(date.hasSuffix(".") ? String(date.dropLast()) : date)
        }
        #if os(macOS)
            if connected {
                let names = OtherVPN.names().joined(separator: ", ")
                if !names.isEmpty, !closed.contains(names) { return .otherVPN(names) }
            }
        #endif
        if let profileID, !LeftOutServers.untold(profileID: profileID).isEmpty {
            return .serverLeftOut(profileID)
        }
        return nil
    }

    var text: String {
        switch self {
        case let .wrongDate(date):
            String(format: String(localized: "The date on this device is wrong: %@. Sites and apps will not open until it is corrected. This usually happens by itself within a couple of minutes; if not, check the date in the settings."), date)
        case let .otherVPN(names):
            String(format: String(localized: "Another VPN is on: %@. Two at once get in each other's way: turn one of them off."), names)
        case .serverLeftOut:
            String(localized: "One server of the key was left out: there is an error in it. The others work")
        }
    }

    #if os(macOS)
        /// The page of the system settings where it is put right.
        var settings: (title: LocalizedStringKey, url: URL)? {
            switch self {
            case .wrongDate: ("Date Settings", URL(string: "x-apple.systempreferences:com.apple.Date-Time-Settings.extension")!)
            case .otherVPN: ("VPN Settings", URL(string: "x-apple.systempreferences:com.apple.NetworkExtensionSettingsUI.NESettingsUIExtension")!)
            case .serverLeftOut: nil
            }
        }
    #endif

    /// A wrong date goes by itself once it is right.
    var closes: Bool {
        if case .wrongDate = self { false } else { true }
    }
}

struct HomeNoticeView: View {
    let notice: HomeNotice
    let close: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Label {
                Text(verbatim: notice.text)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.vpn4tvCaution)
            }
            .font(.callout)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("vpn4tv.notice")
            HStack(spacing: 12) {
                #if os(macOS)
                    if let settings = notice.settings {
                        Button(settings.title) { NSWorkspace.shared.open(settings.url) }
                    }
                #endif
                if notice.closes {
                    Button("OK", action: close)
                }
            }
            #if !os(tvOS)
            .buttonStyle(.bordered)
            .controlSize(.small)
            #endif
        }
        .multilineTextAlignment(.center)
        .onAppear { VPN4TVAccessibility.announce(notice.text) }
    }
}
