import CoreGraphics
import Foundation
import os

/// Signpost categories. Open Instruments → os_signpost to see them.
public enum Signposts {
    public static let subsystem = "io.github.kadraj"
    public static let capture = OSSignposter(subsystem: subsystem, category: "capture")
    public static let editor = OSSignposter(subsystem: subsystem, category: "editor")
    public static let stitch = OSSignposter(subsystem: subsystem, category: "stitch")
    public static let recording = OSSignposter(subsystem: subsystem, category: "recording")
}

public enum KadrajError: Error, Equatable, Sendable {
    case imageCreationFailed
    case encodingFailed
    case unsupportedFormat(String)
    case imageTooLarge(maxDimension: Int)
    case projectCorrupt
    case projectTooNew(version: Int)
    case fileNotReadable
    case diskFull
    case databaseFailed(String)
    case settingsInvalid
    case settingsTooNew(version: Int)
    case recordingFailed(String)
    case nothingRecorded
    case cancelled
}

/// `CGImage` is immutable once created, so sharing it between threads is safe.
public struct SendableImage: @unchecked Sendable, Equatable {
    public let cgImage: CGImage
    public init(_ cgImage: CGImage) { self.cgImage = cgImage }
    public static func == (lhs: SendableImage, rhs: SendableImage) -> Bool { lhs.cgImage === rhs.cgImage }
    public var width: Int { cgImage.width }
    public var height: Int { cgImage.height }
    public var size: CGSize { CGSize(width: cgImage.width, height: cgImage.height) }
}

extension Comparable {
    public func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

public enum DiskSpace {
    /// Bytes available for important work on the volume that holds `url`.
    public static func available(at url: URL) -> Int64? {
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path), probe.pathComponents.count > 1 {
            probe.deleteLastPathComponent()
        }
        let values = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        return values?.volumeAvailableCapacity.map(Int64.init)
    }

    /// Bytes of a file, or of everything inside a folder. 0 when there is nothing.
    public static func size(of url: URL) -> Int64 {
        func bytes(_ url: URL) -> Int64 { Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return bytes(url) }
        guard let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
        return files.compactMap { $0 as? URL }.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true ? bytes($1) : 0) }
    }

    public static func isOutOfSpace(_ error: any Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain, nsError.code == NSFileWriteOutOfSpaceError { return true }
        if nsError.domain == NSPOSIXErrorDomain, nsError.code == Int(ENOSPC) { return true }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? any Error { return isOutOfSpace(underlying) }
        return false
    }
}
