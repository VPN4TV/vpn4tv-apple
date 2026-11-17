import Foundation
import Libbox

// VPN4TV: our libbox does not export the remote command client, so remote
// control is unsupported. The API surface is kept (ExtensionEnvironments and
// views still reference it) but always resolves to the LOCAL command client.
public enum CommandTarget {
    public static var remoteServer: RemoteServer? { nil }

    public static func setRemoteServer(_ server: RemoteServer?) {
        _ = server // no-op: remote control unsupported in this build
    }

    public static var isRemote: Bool { false }

    /// Returns a client for one-shot calls and streamed sessions.
    public static func standaloneClient() throws -> LibboxCommandClient {
        LibboxNewStandaloneCommandClient()!
    }

    /// Returns a dedicated client owned by the caller, who is responsible for
    /// disconnecting it.
    public static func ownedStandaloneClient() throws -> LibboxCommandClient {
        LibboxNewStandaloneCommandClient()!
    }

    /// VPN4TV: the server picked by hand. Selects `tag` in `group` and, when
    /// that changes the pick (`previous`: the server picked before, nil when
    /// unknown), closes the connections already open. The core leaves an open
    /// connection on the server it was opened through, so after a switch a
    /// browser went on through the old server (support chat 2026-11-17:
    /// Gemini kept seeing the old server's country). Apps reconnect through
    /// the new one. As Android ServersScreen.selectServer. Blocks: call it
    /// off the main thread.
    public static func selectServer(_ client: LibboxCommandClient, group: String, tag: String, previous: String?) throws {
        try client.selectOutbound(group, outboundTag: tag)
        if previous != tag {
            do {
                try client.closeConnections()
            } catch {
                NSLog("VPN4TV: open connections not closed after the switch: \(error.localizedDescription)")
            }
        }
    }
}
