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

/// VPN4TV: a start or reload stopped at one of its steps because the tunnel
/// is stopping or its watchdog gave up on it. Not a failure to retry or roll back.
public final class StartAbandoned: ExtensionStartupError {}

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
