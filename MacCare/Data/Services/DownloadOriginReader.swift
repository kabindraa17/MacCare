import CoreServices
import Foundation

/// Reads where a file was downloaded from, from the quarantine information macOS attaches to
/// downloads.
enum DownloadOriginReader {
    static func origin(of url: URL) -> DownloadOrigin? {
        guard let properties = try? url.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties else {
            return nil
        }
        func address(_ key: CFString) -> String? {
            switch properties[key as String] {
            case let url as URL: url.absoluteString
            case let string as String: string
            default: nil
            }
        }
        let origin = DownloadOrigin(
            agent: properties[kLSQuarantineAgentNameKey as String] as? String,
            url: address(kLSQuarantineOriginURLKey) ?? address(kLSQuarantineDataURLKey)
        )
        return origin.description == nil ? nil : origin
    }
}
