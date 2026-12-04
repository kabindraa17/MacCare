import Foundation
import IOKit

/// What a scanned folder is stored on, which decides how many folders are worth listing at once.
enum StorageMedium: Sendable, Equatable {
    /// An SSD, which answers many requests at once.
    case solidState
    /// A hard disk, whose head has to move for each folder, so parallel listing mostly adds seeking.
    case rotational
    /// A network volume, where each request waits on the server.
    case network
    /// A local disk that doesn't say what it is, such as some USB drives.
    case unknown

    /// The medium of the volume holding `url`. Reads only volume information, never the folder.
    static func of(_ url: URL) -> StorageMedium {
        let values = try? url.resourceValues(forKeys: [.volumeIsLocalKey, .volumeIsInternalKey])
        if values?.volumeIsLocal == false { return .network }
        if let reported = reportedMedium(of: url) { return reported }
        // Every Mac that runs MacCare has an internal SSD.
        return values?.volumeIsInternal == true ? .solidState : .unknown
    }

    /// The medium the disk driver reports, from the I/O Registry, for the device the volume is
    /// mounted from. APFS volumes are found through their container's physical disk.
    private static func reportedMedium(of url: URL) -> StorageMedium? {
        var info = statfs()
        let status = url.withUnsafeFileSystemRepresentation { path in
            path.map { statfs($0, &info) } ?? -1
        }
        guard status == 0 else { return nil }
        let device = withUnsafeBytes(of: &info.f_mntfromname) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        guard device.hasPrefix("/dev/") else { return nil }

        let service = IOServiceGetMatchingService(
            kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, String(device.dropFirst(5)))
        )
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }

        let characteristics = IORegistryEntrySearchCFProperty(
            service, kIOServicePlane, "Device Characteristics" as CFString, kCFAllocatorDefault,
            IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        ) as? [String: Any]
        switch characteristics?["Medium Type"] as? String {
        case "Solid State": return .solidState
        case "Rotational": return .rotational
        default: return nil
        }
    }
}

/// How many folders a scan lists at once.
enum ScanParallelism {
    /// Workers for scanning `url`, from the medium it's stored on and this Mac's processors.
    static func workers(for url: URL) -> Int {
        workers(for: .of(url), processorCount: ProcessInfo.processInfo.activeProcessorCount)
    }

    /// Up to 8 workers on an SSD, leaving two processors for the rest of the app and the system.
    /// Hard disks and network volumes get 2, which overlaps waiting without much extra seeking.
    static func workers(for medium: StorageMedium, processorCount: Int) -> Int {
        let fast = min(8, max(2, processorCount - 2))
        switch medium {
        case .solidState: return fast
        case .unknown: return min(4, fast)
        case .rotational, .network: return 2
        }
    }
}
