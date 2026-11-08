import Foundation
import Libbox

// VPN4TV: our libbox fork (sing-box 1.14 alpha.11 line) wraps string-returning
// gomobile exports in LibboxStringBox to dodge a cgo string-copy crash on
// 32-bit ARM. Upstream sing-box-for-apple expects plain Strings. These shims
// unwrap the boxes in ONE place; call-sites use the VT* names. When the core
// is rebased onto a libbox that returns plain strings again, delete this file
// and rename the call-sites back.

@inlinable public func VTVersion() -> String { LibboxVersion()?.value ?? "" }

/// VPN4TV: the core version as the UI shows it, without the pre-release tag:
/// "1.14.0-beta.2-528fb4163" reads "1.14.0-528fb4163". App Review 2.2 keeps betas
/// off the App Store, and the core's tag is upstream's, not our app's. Requests
/// and crash reports keep the full VTVersion().
public func VTDisplayVersion() -> String {
    VTVersion().replacingOccurrences(of: #"-(alpha|beta|rc)(\.\d+)?"#, with: "", options: .regularExpression)
}
@inlinable public func VTGoVersion() -> String { LibboxGoVersion()?.value ?? "" }
@inlinable public func VTFormatBitrate(_ bps: Int64) -> String { LibboxFormatBitrate(bps)?.value ?? "" }
@inlinable public func VTFormatBytes(_ length: Int64) -> String { LibboxFormatBytes(length)?.value ?? "" }
@inlinable public func VTFormatDuration(_ duration: Int64) -> String { LibboxFormatDuration(duration)?.value ?? "" }
@inlinable public func VTFormatFQDN(_ fqdn: String?) -> String { LibboxFormatFQDN(fqdn)?.value ?? "" }
@inlinable public func VTFormatMemoryBytes(_ length: Int64) -> String { LibboxFormatMemoryBytes(length)?.value ?? "" }
@inlinable public func VTFormatNATFiltering(_ value: Int32) -> String { LibboxFormatNATFiltering(value)?.value ?? "" }
@inlinable public func VTFormatNATMapping(_ value: Int32) -> String { LibboxFormatNATMapping(value)?.value ?? "" }
@inlinable public func VTProxyDisplayType(_ type: String?) -> String { LibboxProxyDisplayType(type)?.value ?? "" }
@inlinable public func VTRandomHex(_ length: Int32) -> String { LibboxRandomHex(length)?.value ?? "" }
@inlinable public func VTDebugGoroutineDump() -> String { LibboxDebugGoroutineDump()?.value ?? "" }
@inlinable public func VTOutlineLog() -> String { LibboxOutlineLog()?.value ?? "" }
@inlinable public func VTWireproxyLog() -> String { LibboxWireproxyLog()?.value ?? "" }
@inlinable public func VTGenerateRemoteProfileImportLink(_ name: String?, _ remoteURL: String?) -> String {
    LibboxGenerateRemoteProfileImportLink(name, remoteURL)?.value ?? ""
}
