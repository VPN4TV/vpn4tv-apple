import Foundation
import Libbox

public extension Profile {
    var shareLink: URL {
        URL(string: VTGenerateRemoteProfileImportLink(name, remoteURL!))!
    }
}
