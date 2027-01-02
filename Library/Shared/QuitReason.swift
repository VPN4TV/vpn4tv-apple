#if os(macOS)
    import CoreServices
    import Foundation

    /// VPN4TV: why the system asks the app to quit.
    public enum QuitReason {
        /// The person signs out, or the Mac restarts or shuts down. When somebody
        /// quits this app, from its menu or the Dock, the event has no reason.
        public static func isEndOfSession(_ event: NSAppleEventDescriptor?) -> Bool {
            guard let event, event.eventID == AEEventID(kAEQuitApplication) else { return false }
            let keyword = AEKeyword(kAEQuitReason)
            let reason = event.attributeDescriptor(forKeyword: keyword) ?? event.paramDescriptor(forKeyword: keyword)
            return [kAELogOut, kAEReallyLogOut, kAERestart, kAEShowRestartDialog, kAEShutDown, kAEShowShutdownDialog].contains { OSType($0) == reason?.enumCodeValue }
        }
    }
#endif
