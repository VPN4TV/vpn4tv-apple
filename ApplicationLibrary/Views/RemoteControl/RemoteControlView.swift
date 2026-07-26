import SwiftUI

// VPN4TV: remote control requires the libbox remote command client, which our
// libbox fork does not export. The original RemoteControl UI (server list,
// editor, probe) was removed; this stub keeps navigation destinations
// compiling until the menu entry itself is removed during rebranding.
@MainActor
public struct RemoteControlView: View {
    public init() {}
    public var body: some View {
        FormView {
            Text("Remote control is not available in this build.")
        }
    }
}
