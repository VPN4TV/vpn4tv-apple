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
}
