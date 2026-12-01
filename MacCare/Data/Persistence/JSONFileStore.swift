import Foundation
import os

/// Reads and writes one Codable value as a JSON file. Writes are atomic.
///
/// If the file can't be decoded, it's renamed rather than deleted, and the error says where it went,
/// so a damaged file never silently discards data and never leaves the app stuck.
struct JSONFileStore<Value: Codable & Sendable>: Sendable {
    let fileURL: URL

    func load() throws -> Value? {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        } catch {
            throw MacCareError.persistenceFailed(reason: error.localizedDescription)
        }

        do {
            return try Self.decoder.decode(Value.self, from: data)
        } catch {
            let backupURL = fileURL.deletingPathExtension()
                .appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970)).json")
            do {
                try FileManager.default.moveItem(at: fileURL, to: backupURL)
                Logger.persistence.error("Moved unreadable \(fileURL.lastPathComponent, privacy: .public) aside")
                throw MacCareError.persistenceFailed(
                    reason: "“\(fileURL.lastPathComponent)” was unreadable and was moved to “\(backupURL.lastPathComponent)”."
                )
            } catch let error as MacCareError {
                throw error
            } catch {
                throw MacCareError.persistenceFailed(
                    reason: "“\(fileURL.lastPathComponent)” is unreadable and couldn't be moved aside: \(error.localizedDescription)"
                )
            }
        }
    }

    func save(_ value: Value) throws {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            let data = try Self.encoder.encode(value)
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            throw MacCareError.persistenceFailed(reason: Self.isOutOfSpace(error)
                ? "There isn't enough free space on your disk. Free up some space, then try again."
                : error.localizedDescription)
        }
    }

    /// True when writing failed because the disk is full.
    static func isOutOfSpace(_ error: any Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain, nsError.code == NSFileWriteOutOfSpaceError { return true }
        if nsError.domain == NSPOSIXErrorDomain, nsError.code == Int(ENOSPC) { return true }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError { return isOutOfSpace(underlying) }
        return false
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
