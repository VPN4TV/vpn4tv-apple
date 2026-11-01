import Foundation

public enum FullDiskAccessPermissionRequired: Error {
    case error
}

public class ExtensionStartupError: Error {
    let message: String

    public init(_ message: String) {
        self.message = message
    }
}

/// VPN4TV: the start watchdog gave up on the core; a start that failed this way is not retried.
public final class ServiceStartTimeout: ExtensionStartupError {}

extension ExtensionStartupError: LocalizedError {
    public var errorDescription: String? {
        message
    }
}

extension ExtensionStartupError: CustomNSError {
    public static var errorDomain: String {
        "ExtensionStartupError"
    }

    public var errorCode: Int {
        1
    }

    public var errorUserInfo: [String: Any] {
        [NSLocalizedDescriptionKey: message]
    }
}
