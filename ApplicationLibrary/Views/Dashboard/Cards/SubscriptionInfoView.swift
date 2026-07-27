import Library
import SwiftUI

// VPN4TV: shows subscription state under the selected profile.
// Own subscription (remoteURL on api.vpn4tv.com) → expiry only (Premium is
// time-based). Third-party subscription → used/total traffic + expiry.
struct SubscriptionInfoView: View {
    let profileID: Int64
    let remoteURL: String?

    @State private var info: SubscriptionUserInfo?

    private var isOwn: Bool { remoteURL?.contains("api.vpn4tv.com") == true }

    private var expiryText: (String, Bool)? { // (text, isExpired)
        guard let e = info?.expireEpochSec, e > 0 else { return nil }
        let date = Date(timeIntervalSince1970: Double(e))
        let f = DateFormatter()
        f.dateFormat = "d MMM yyyy"
        if info?.isExpired == true {
            return (String(localized: "Expired"), true)
        }
        return (String(format: String(localized: "Until %@"), f.string(from: date)), false)
    }

    private var trafficText: String? {
        guard let info, let total = info.total, total > 0 else { return nil }
        let used = (info.upload ?? 0) + (info.download ?? 0)
        return "\(VTFormatBytes(used)) / \(VTFormatBytes(total))"
    }

    var body: some View {
        // NOTE: the loading .task must hang off a real container, not a `Group`
        // that collapses to EmptyView when there is no data yet — SwiftUI drops
        // the task in that case and the info would never load.
        VStack(alignment: .leading, spacing: 4) {
            if let info, info.expireEpochSec != nil || info.total != nil {
                if !isOwn, let traffic = trafficText {
                    Label(traffic, systemImage: "arrow.up.arrow.down")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let (text, expired) = expiryText {
                    Label(text, systemImage: "calendar")
                        .font(.footnote)
                        .foregroundStyle(expired ? .red : .secondary)
                }
            }
        }
        .task(id: profileID) {
            info = await SubscriptionInfo.load(profileID: profileID)
            // Nothing stored yet (profile added before userinfo was persisted,
            // or imported another way) — fetch it once from the subscription.
            if info == nil, let remoteURL, !remoteURL.isEmpty {
                if let fetched = try? await SubscriptionInfo.fetch(remoteURL, headers: await HwidService.deviceHeaders()).userInfo {
                    await SubscriptionInfo.persist(fetched, profileID: profileID)
                    info = fetched
                }
            }
        }
    }
}
