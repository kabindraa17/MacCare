import CoreServices
import Foundation

/// Reads when a download was added to its folder, from the file system, and when it was last
/// opened, from Spotlight. Spotlight may have no record, for example for folders it doesn't index.
struct SpotlightDownloadUsage: DownloadUsageReading {
    func usage(of url: URL) -> DownloadUsage {
        let added = (try? url.resourceValues(forKeys: [.addedToDirectoryDateKey]))?.addedToDirectoryDate
        let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL)
        return DownloadUsage(
            dateAdded: added ?? item.flatMap { MDItemCopyAttribute($0, kMDItemDateAdded) as? Date },
            lastOpened: item.flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date }
        )
    }
}
