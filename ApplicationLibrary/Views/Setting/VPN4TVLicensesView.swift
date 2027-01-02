import Library
import SwiftUI

// VPN4TV: third-party / open-source acknowledgements. The app bundles sing-box
// and several proxy cores + Swift packages; list them with their licenses.
public struct VPN4TVLicensesView: View {
    struct Item: Identifiable {
        var id: String { name }
        let name: String
        let license: String
        let url: String
    }

    /// Where the source of this app is: the GPL's own condition.
    static let source = "https://github.com/VPN4TV/vpn4tv-apple"

    /// One list for every copy of this view, its rows known by their names. With
    /// numbers given anew each copy was another page: on the Mac the settings make
    /// one whenever they are drawn, the new page had them drawn again, and the app
    /// hung, one time in five on an idle Mac and two in three on a busy one.
    private static let items: [Item] = [
        .init(name: "VPN4TV", license: "GPL-3.0", url: source),
        .init(name: "sing-box-xhttp", license: "GPL-3.0", url: "https://github.com/VPN4TV/sing-box-xhttp"),
        .init(name: "sing-box", license: "GPL-3.0", url: "https://github.com/SagerNet/sing-box"),
        .init(name: "Xray-core", license: "MPL-2.0", url: "https://github.com/XTLS/Xray-core"),
        .init(name: "outline-sdk", license: "Apache-2.0", url: "https://github.com/Jigsaw-Code/outline-sdk"),
        .init(name: "amneziawg-go", license: "MIT", url: "https://github.com/amnezia-vpn/amneziawg-go"),
        .init(name: "TrustTunnel Client", license: "Apache-2.0", url: "https://github.com/VPN4TV/trusttunnel-client"),
        .init(name: "NaiveProxy", license: "BSD-3-Clause", url: "https://github.com/klzgrad/naiveproxy"),
        .init(name: "gVisor", license: "Apache-2.0", url: "https://github.com/google/gvisor"),
        .init(name: "GRDB.swift", license: "MIT", url: "https://github.com/groue/GRDB.swift"),
        .init(name: "swift-markdown-ui", license: "MIT", url: "https://github.com/gonzalezreal/swift-markdown-ui"),
        .init(name: "QRCode", license: "MIT", url: "https://github.com/dagronf/qrcode"),
        .init(name: "PLCrashReporter", license: "MIT", url: "https://github.com/microsoft/plcrashreporter"),
    ]

    public init() {}

    public var body: some View {
        FormView {
            ForEach(Self.items) { item in
                #if os(tvOS)
                    // Focusable, or the remote could not scroll past the first
                    // screen: tvOS scrolls by moving the focus.
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: item.name).font(.headline)
                        Text(verbatim: "\(item.license) · \(item.url)")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    .focusable()
                #else
                    Link(destination: URL(string: item.url)!) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: item.name)
                                Text(verbatim: item.license).font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            // VPN4TV: the forward variant turns for right-to-left
                            // languages (HIG, right to left: flip what points to
                            // where it leads); iOS 14 and macOS 11.
                            Image(systemName: "arrow.up.forward.square").foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                #endif
            }
        }
        // VPN4TV: a title under 15 characters (HIG, toolbars › titles):
        // «Лицензии с открытым кодом» was cut off; the Settings row keeps it.
        .navigationTitle("Licenses")
    }
}
