import Foundation

/// VPN4TV: the date of the device. By a wrong one no certificate is good, so nothing opens, with the VPN or without it.
public enum DeviceDate {
    /// Earlier than the newest list of our addresses the app was built with: no clock that goes right says so.
    public static func isWrong(_ now: Date = Date()) -> Bool {
        guard let built = MirrorList.builtIn?.number else { return false }
        return now.timeIntervalSince1970 < Double(built)
    }
}
