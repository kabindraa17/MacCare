import Foundation

struct VolumeInfoService: VolumeInfoProviding {
    func volumeInfo(for url: URL) throws -> VolumeInfo {
        let values = try url.resourceValues(forKeys: [
            .volumeNameKey,
            .volumeLocalizedFormatDescriptionKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
        ])
        guard let total = values.volumeTotalCapacity, let available = values.volumeAvailableCapacity, total > 0 else {
            throw MacCareError.volumeInfoUnavailable(path: url.path)
        }
        return VolumeInfo(
            name: values.volumeName ?? "Startup Disk",
            formatDescription: values.volumeLocalizedFormatDescription,
            totalCapacity: Int64(total),
            availableCapacity: Int64(available),
            availableForImportantUsage: values.volumeAvailableCapacityForImportantUsage
        )
    }
}
