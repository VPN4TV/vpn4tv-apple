import Foundation
import Library
import NetworkExtension

Variant.useSystemExtension = true
FilePath.systemExtensionHome = FileManager.default.homeDirectoryForCurrentUser

autoreleasepool {
    NEProvider.startSystemExtensionMode()
}

dispatchMain()
