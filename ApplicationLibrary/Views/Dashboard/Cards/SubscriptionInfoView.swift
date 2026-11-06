import Library
import SwiftUI

// VPN4TV: shows subscription state under the selected profile.
// Own subscription (remoteURL on api.vpn4tv.com) → expiry only (Premium is
// time-based). Third-party subscription → used/total traffic + expiry.
// On Home the info comes from Home, which loads it with the selection and sets
// it from every update (this view fetched once per profile before, so an update
// or a renewal did not show until the app was opened again).
struct SubscriptionInfoView: View {
    private let given: SubscriptionUserInfo?
    private let profileID: Int64?
    let remoteURL: String?
    @State private var stored: SubscriptionUserInfo?

    /// Home: the info it keeps current.
    init(info: SubscriptionUserInfo?, remoteURL: String?) {
        given = info
        profileID = nil
        self.remoteURL = remoteURL
    }

    /// The upstream profile card: what is stored for the profile.
    init(profileID: Int64, remoteURL: String?) {
        given = nil
        self.profileID = profileID
        self.remoteURL = remoteURL
    }

    private var info: SubscriptionUserInfo? {
        profileID == nil ? given : stored
    }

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
        VStack(alignment: .leading, spacing: 4) {
            if let info, info.expireEpochSec != nil || info.total != nil {
                if !isOwn, let traffic = trafficText {
                    Label(traffic, systemImage: "arrow.up.arrow.down")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let (text, expired) = expiryText {
                    // VPN4TV: as on Android, an expired key reads in red and
                    // nothing more; a start refreshes it first (ExtensionProfile).
                    Label(text, systemImage: "calendar")
                        .font(.footnote)
                        .foregroundStyle(expired ? .red : .secondary)
                }
            }
        }
        // A real container carries the task: a Group that collapses to
        // EmptyView while there is no data would drop it.
        .task(id: profileID) {
            if let profileID {
                stored = await SubscriptionInfo.load(profileID: profileID)
            }
        }
    }
}
